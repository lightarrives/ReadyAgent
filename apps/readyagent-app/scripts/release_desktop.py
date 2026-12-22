#!/usr/bin/env python3
"""Publish one immutable ReadyAgent source revision from macOS, or audit it read-only."""

import argparse
import base64
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

import requests

from desktop_actions import Actions, ACTIONS, WIN, SYNC, active
from desktop_artifacts import (
    APP,
    ROOT,
    REPO,
    WEB,
    VERSION,
    MAC,
    TARGETS,
    MAC_SUM,
    CDN,
    number,
    names,
    filename,
    feed,
    sha,
    index,
    asset_lock,
    verify_feed,
    verify_release,
    check_cdn,
    require,
)

MIRROR = Path.home() / ".codex/skills/desktop-release/scripts/desktop.sh"
OUTPUT = APP / "build/macos-release"
API = "https://api.github.com/repos/" + REPO


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def write(path, obj):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
        json.dump(obj, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)


def retry(fn):
    for i in range(4):
        try:
            return fn()
        except requests.RequestException as exc:
            if i == 3 or (
                exc.response is not None and exc.response.status_code not in (408, 429, 500, 502, 503, 504)
            ):
                status = exc.response.status_code if exc.response is not None else "network"
                raise RuntimeError(f"Download/API error ({status})") from None
            time.sleep(2 ** (i + 1))


class GitHub:
    def __init__(self):
        self.auth = {
            "Authorization": "Bearer "
            + subprocess.check_output(
                ["gh", "auth", "token", "--hostname", "github.com"], text=True, timeout=20
            ).strip()
        }

    def get(self, path, params=None, missing=False):
        def load():
            r = requests.get(
                API + "/" + path, params=params, headers=self.auth, timeout=35, allow_redirects=False
            )
            if missing and r.status_code == 404:
                return None
            r.raise_for_status()
            require(r.status_code == 200, f"Unexpected GitHub response: {path}")
            return r.json()

        return retry(load)

    def pages(self, path, key=None, params=None):
        items = []
        for page in range(1, 101):
            data = self.get(path, {**(params or {}), "page": page, "per_page": 100})
            rows = data[key] if key else data
            items.extend(rows)
            if len(rows) < 100:
                return items
        raise RuntimeError("Pagination limit: " + path)

    def pending(self, workflow, title=None):
        # Do not dispatch if an old queued/waiting job for this tag is still alive.
        for status in ("queued", "in_progress", "waiting", "pending", "requested"):
            runs = self.pages(f"actions/workflows/{workflow}/runs", "workflow_runs", {"status": status})
            if any(active(r) and (not title or r["display_title"] == title) for r in runs):
                return True
        return False

    def change(self, method, path, payload=None, file=None):
        # Never replay an ambiguous write. Resume by reading the Release ID and asset digests.
        if file:
            with file.open("rb") as stream:
                r = requests.post(
                    f"https://uploads.github.com/repos/{REPO}/{path}",
                    params={"name": file.name},
                    data=stream,
                    allow_redirects=False,
                    headers={**self.auth, "Content-Type": "application/octet-stream"},
                    timeout=900,
                )
        else:
            r = requests.request(
                method, API + "/" + path, json=payload, headers=self.auth, allow_redirects=False, timeout=60
            )
        require(
            r.status_code in (200, 201), f"{method} {path} HTTP {r.status_code}. Check release and --resume"
        )
        return r.json()

    @staticmethod
    def fetch(url, limit, missing=False):
        def read():
            # Public downloads never receive GitHub authorization.
            with requests.get(url, params={"r": time.time_ns()}, timeout=(15, 90), stream=True) as r:
                if missing and r.status_code == 404:
                    return None
                r.raise_for_status()
                data = bytearray()
                for chunk in r.iter_content(1 << 20):
                    data.extend(chunk)
                    require(len(data) <= limit, "Oversized response: " + url)
                return bytes(data)

        return retry(read)

    def channel(self, host, target):
        data = self.fetch(host + "channels/stable/" + target + ".json", 65536, missing=True)
        return json.loads(data) if data else None

    def website(self, target, channel):
        endpoint = "https://lightarrives.com/api/agent-bus/v1/app/download/latest"
        query = {"platform": "windows"} if target == "windows" else {"platform": "macos", "arch": target}
        expected = CDN + channel["path"]

        def probe():
            with requests.get(
                endpoint, params=query, headers={"Range": "bytes=16384-16447"}, stream=True, timeout=30
            ) as response:
                response.raise_for_status()
                if (
                    response.url.split("?")[0] != expected
                    or response.status_code != 206
                    or response.headers.get("Content-Range") != f"bytes 16384-16447/{channel['size']}"
                    or len(response.raw.read(64)) != 64
                ):
                    return False
            head = requests.head(expected, timeout=30)
            head.raise_for_status()
            return head.headers.get("Content-Length") == str(channel["size"])

        for attempt in range(5):
            if retry(probe):
                print("Website verified", target, expected, flush=True)
                return
            if attempt < 4:
                time.sleep(15)
        raise ValueError(f"Website has not switched to {expected}. Check the redirect and --resume")


def features(version, platform):
    text = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8-sig")
    entry = re.findall(rf"^## ReadyAgent {re.escape(version)} *\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    require(len(entry) == 1, f"Prepare one CHANGELOG.md section for ReadyAgent {version} before tagging")
    section = re.findall(rf"^### {platform} 更新 *\n(.*?)(?=^### |\Z)", entry[0], re.M | re.S)
    bullets = re.findall(r"^- \S.*$", section[0], re.M) if len(section) == 1 else []
    require(bullets, f"Add confirmed '- ' bullets to CHANGELOG.md / ### {platform} 更新")
    return "\n".join(bullets)


def notes(version, commit, out):
    base = f"{WEB}/releases/download/v{version}/"
    rows = []
    for t, arch in zip(MAC, ["Apple Silicon（M 系列）", "Intel（x64）"]):
        name = filename(version, t)
        rows.append(
            f"| macOS | {arch} | [下载 DMG]({base + name}) | {(out / name).stat().st_size / 2**20:.2f} MiB |"
        )
    return f"""## 下载 ReadyAgent {version}

| 平台 | 架构 | 安装包 | 大小 |
| --- | --- | --- | ---: |
{chr(10).join(rows)}

M 系列芯片请选择 Apple Silicon，Intel 处理器请选择 Intel。两个安装包均支持 macOS 13.5 及以上版本，已通过 Developer ID 签名和 Apple 公证。下载后可用 [SHA-256 校验文件]({base}SHA256SUMS) 核对。

## macOS 更新

{features(version, "macOS")}

[查看本次发布的源码]({WEB}/commit/{commit})"""


def windows_bullets(body):
    section = re.search(
        r"^## Windows 更新 *\n(.*?)(?=^## |\Z)", (body or "").replace("\r\n", "\n"), re.M | re.S
    )
    return re.findall(r"^- \S.*$", section[1], re.M) if section else []


class Release:
    def __init__(self, args, api, out, commit, build):
        self.args, self.api, self.out = args, api, out
        self.version, self.build, self.commit = args.version, build, commit
        self.tag = "v" + args.version
        self.statefile = out / "release-state.json"
        self.notes_digest = None
        identity = dict(repo=REPO, tag=self.tag, build=build, commit=commit)
        self.state = identity.copy()
        if not args.check and self.statefile.exists():
            self.state = json.loads(self.statefile.read_text())
            require(all(self.state[k] == v for k, v in identity.items()), "Local release lock mismatch")
        self.actions = Actions(
            api, self.state, self.save, self.guard, args.interval, args.grace, args.timeout
        )

    def save(self):
        require(not self.args.check, "Read-only audit")
        write(self.statefile, self.state)

    def lookup(self):
        matches = []
        previous = []
        for r in self.api.pages("releases"):
            tag = r["tag_name"]
            if not r["draft"] and not r["prerelease"] and re.fullmatch("v" + VERSION, tag):
                require(number(tag[1:]) <= number(self.version), f"Newer stable release {tag}. Stop")
                if tag != self.tag:
                    previous.append(tag)
            if tag == self.tag:
                matches.append(r)
        require(len(matches) <= 1, "Multiple releases with same tag")
        if not matches and previous:
            tag = max(previous, key=lambda t: number(t[1:]))
            prev = self.api.get("contents/apps/readyagent-app/pubspec.yaml", {"ref": tag})
            manifest = base64.b64decode(prev["content"]).decode()
            m = re.search(rf"^version: {re.escape(tag[1:])}\+([1-9]\d*)\s*$", manifest, re.M)
            require(m and self.build > int(m[1]), f"Build must increase from {tag}")
        return matches[0] if matches else None

    def guard(self, draft=False):
        r = self.lookup()
        require(
            r
            and r["id"] == self.state["releaseId"]
            and r["draft"] == draft
            and not r["prerelease"]
            and r["tag_name"] == self.tag,
            "Release identity or status changed",
        )
        if draft:
            require(r["target_commitish"] == self.commit, "Wrong draft commit")
            require(not self.api.get("git/ref/tags/" + self.tag, missing=True), "Tag already exists")
        else:
            require(self.api.get("commits/refs/tags/" + self.tag)["sha"] == self.commit, "Tag moved")
            require(r["published_at"] == self.state["published"], "Publication timestamp changed")
        for key in ("mac", "assets"):
            if key in self.state:
                require(asset_lock(r, self.state[key]) == self.state[key], f"Pinned {key} assets changed")
        if self.notes_digest:
            require(
                sha((r.get("body") or "").encode()) == self.notes_digest,
                "Release notes changed during sync. Inspect the Windows download row and release notes",
            )
        return r

    def ensure_source(self):
        require(
            git("rev-parse", "HEAD") == self.commit and not git("status", "--porcelain"),
            "Commit release changes and keep the source tree clean",
        )
        require(self.api.get("commits/main")["sha"] == self.commit, "Push the release commit to main first")

    def mac(self):
        expected = names(self.version, MAC)
        self.ensure_source()
        sums = []
        for t in MAC:
            name = filename(self.version, t)
            dmg = self.out / name
            if not self.state.get("packaged_" + t):
                if not self.state.get("building_" + t):
                    require(
                        not dmg.exists() and not (self.out / (".work-" + t)).exists(),
                        f"Untracked {t} build output. Inspect {self.out}",
                    )
                    self.state["building_" + t] = True
                    self.save()
                subprocess.run(
                    [
                        "bash",
                        str(APP / "scripts/package_macos.sh"),
                        self.version,
                        str(self.build),
                        t,
                        str(self.out),
                    ],
                    cwd=APP,
                    check=True,
                    timeout=8000,
                )
            data = dmg.read_bytes()
            verify_feed(
                (self.out / feed(t)).read_bytes(),
                data,
                t,
                self.version,
                self.build,
                f"{WEB}/releases/download/{self.tag}/{name}",
            )
            digest = sha(data)
            del data
            require(self.state.get("packaged_" + t, digest) == digest, "Local DMG changed: " + t)
            self.state["packaged_" + t] = digest
            self.save()
            sums.append(f"{digest}  {name}\n")
        checksum = self.out / MAC_SUM
        content = "".join(sums).encode()
        if not checksum.exists():
            checksum.write_bytes(content)
        require(checksum.read_bytes() == content, "Existing SHA256SUMS conflicts")
        self.ensure_source()
        return expected

    def publish(self, draft):
        expected = self.mac()
        if not draft:
            require(not self.lookup(), "Release appeared during build. Inspect before resuming")
            require(not self.api.get("git/ref/tags/" + self.tag, missing=True), "Tag conflict")
            body = notes(self.version, self.commit, self.out)
            self.state["creating"] = True
            self.save()
            draft = self.api.change(
                "POST",
                "releases",
                dict(
                    draft=True,
                    prerelease=False,
                    target_commitish=self.commit,
                    tag_name=self.tag,
                    name="ReadyAgent " + self.version,
                    body=body,
                ),
            )
        self.state["releaseId"] = draft["id"]
        self.save()
        path = "releases/" + str(draft["id"])
        local = {name: "sha256:" + sha((self.out / name).read_bytes()) for name in expected}
        for name in expected:
            assets = index(self.guard(draft=True))
            require(set(assets) <= set(expected), "Unexpected draft assets")
            for k, a in assets.items():
                require(
                    a["state"] == "uploaded"
                    and a["digest"] == local[k]
                    and a["size"] == (self.out / k).stat().st_size,
                    f"Conflicting asset: {k}",
                )
            if name not in assets:
                self.api.change("POST", path + "/assets", file=self.out / name)
        draft = self.guard(draft=True)
        locked = asset_lock(draft, expected)
        require(
            set(index(draft)) == set(expected) and all(locked[k]["digest"] == local[k] for k in expected),
            "Draft verification failed",
        )
        self.state["mac"] = locked
        self.state["windows_bullets"] = (
            windows_bullets(draft.get("body")) or features(self.version, "Windows").splitlines()
        )
        self.state["floor"] = max(
            (r["id"] for r in self.api.get("actions/runs", {"per_page": 10})["workflow_runs"]), default=0
        )
        self.save()
        self.ensure_source()
        self.guard(draft=True)
        # The Windows publisher owns subsequent edits. Do not PATCH the draft body again.
        return self.api.change("PATCH", path, dict(draft=False, make_latest="true"))

    def run(self):
        r = self.lookup()
        check = self.args.check
        if not check and not self.args.resume:
            require(not r and not self.statefile.exists(), "Existing release or state. Use --resume")
        if not check and self.args.resume and not self.statefile.exists():
            require(r and not r["draft"], "No local session or published release to resume")
        if "releaseId" in self.state:
            require(r and r["id"] == self.state["releaseId"], "Release deleted or replaced")
        if not r or r["draft"]:
            require(not check, "No public release for " + self.tag)
            require(
                not r or (self.state.get("creating") and r["target_commitish"] == self.commit),
                "Unrecognized draft. Inspect on GitHub",
            )
            require(not self.api.get("git/ref/tags/" + self.tag, missing=True), "Tag conflict")
            for platform in ("macOS", "Windows"):
                features(self.version, platform)
            self.save()
            r = self.publish(r)
        require(r["published_at"] and not r["draft"], "Release is not live")
        self.state.setdefault("releaseId", r["id"])
        self.state.setdefault("published", r["published_at"])
        r = self.guard()
        self.state["mac"] = asset_lock(r, names(self.version, MAC))
        if not check:
            self.save()
            if "assets" not in self.state:
                r = self.actions.wait_windows()
        plan = verify_release(r, self.version, self.build, self.commit, self.api.fetch)
        if "windows_bullets" in self.state:
            require(
                windows_bullets(r.get("body")) == self.state["windows_bullets"],
                "Windows notes differ from the confirmed release bullets",
            )
        self.notes_digest = sha((r.get("body") or "").encode())
        self.state["assets"] = plan["assets"]
        print("GitHub verified", self.tag, self.build, self.commit, r["id"], flush=True)
        if check:
            require(self.actions.matches(plan), "R2 incomplete")
        else:
            self.save()
            self.actions.wait_r2(plan)
            self.guard()
            require(self.actions.matches(plan), "R2 changed")
            if not self.state.get("mirrored"):
                self.mirror(plan)
        check_cdn(plan, self.api.fetch, self.api.channel)
        for t in TARGETS:
            self.api.website(t, plan["targets"][t]["channel"])
        self.guard()
        require(self.actions.matches(plan), "R2 changed after verification")
        if not check:
            self.state["mirrored"] = True
            self.save()
        print("Verified", WEB + "/releases/tag/" + self.tag, flush=True)

    def mirror(self, plan):
        plan_path = self.out / "verified-release.json"
        write(plan_path, plan)
        command = [
            "bash",
            str(MIRROR),
            "readyagent",
            "--publish",
            "--version",
            self.version,
            "--release-plan",
            str(plan_path),
        ]
        for t in TARGETS:
            command.extend(["--target", t])
        subprocess.run(
            command, env={**os.environ, "RELEASE_PYTHON": sys.executable}, check=True, timeout=3600
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="X.Y.Z from the pushed pubspec.yaml")
    mode = parser.add_mutually_exclusive_group(required=True)
    for flag in ("publish", "resume", "check"):
        mode.add_argument("--" + flag, action="store_true")
    parser.add_argument("--interval", type=int, default=20, help="Seconds between polls")
    parser.add_argument("--grace", type=int, default=180, help="Wait before one fallback dispatch")
    parser.add_argument("--timeout", type=int, default=5400, help="Seconds per Actions phase")
    args = parser.parse_args()
    number(args.version)
    require(
        args.interval > 0 and args.grace >= 60 and args.timeout > args.grace, "Invalid polling parameters"
    )
    out = OUTPUT / args.version
    manifest = (APP / "pubspec.yaml").read_text()
    match = re.search(rf"^version: {re.escape(args.version)}\+([1-9]\d*)\s*$", manifest, re.M)
    require(match, "Check out the requested pubspec version")
    build = int(match[1])
    api = GitHub()
    commit = git("rev-parse", "HEAD")
    if args.check or args.resume:
        state = out / "release-state.json"
        if args.resume and state.exists():
            commit = json.loads(state.read_text())["commit"]
            require(re.fullmatch(r"[0-9a-f]{40}", commit), "Invalid saved commit")
        else:
            commit = git("rev-parse", "refs/tags/v" + args.version + "^{commit}")
        for f in ["pubspec.yaml", "windows/packaging/ed25519-public-key.txt", "macos/Runner/Info.plist"]:
            require(
                git("show", f"{commit}:apps/readyagent-app/{f}") == (APP / f).read_text().strip(),
                "Local file differs from release commit: " + f,
            )
        if args.check:
            Release(args, api, out, commit, build).run()
            return
    require(sys.platform == "darwin", "Publish on the signing Mac")
    require(git("branch", "--show-current") == "main", "Use main")
    help_text = subprocess.check_output(
        ["bash", str(MIRROR), "readyagent", "--help"],
        env={**os.environ, "RELEASE_PYTHON": sys.executable},
        text=True,
    )
    require("--release-plan" in help_text, "Update the desktop-release skill before publishing")
    out.mkdir(parents=True, exist_ok=True)
    with (OUTPUT / ".publish.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("Another local desktop release is active") from None
        Release(args, api, out, commit, build).run()


if __name__ == "__main__":
    try:
        main()
    except (Exception, KeyboardInterrupt) as exc:
        # Do not expose signed redirect URLs or authentication errors with request details.
        reason = (
            str(exc) if isinstance(exc, (ValueError, RuntimeError, FileNotFoundError)) else type(exc).__name__
        )
        print("Release stopped:", reason, file=sys.stderr)
        print(f"{ACTIONS}/workflows/{WIN}\n{ACTIONS}/workflows/{SYNC}", file=sys.stderr)
        sys.exit(1)
