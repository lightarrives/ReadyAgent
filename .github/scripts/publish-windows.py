"""Publish a verified Windows build from this run. Never execute downloaded files."""
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile

APP = Path("apps/readyagent-app")
PUBLIC = APP / "windows/packaging/ed25519-public-key.txt"
OUT = Path("output")
FEED = "appcast-windows-x64.xml"
SUMS = "SHA256SUMS-windows-x64"
REPO = "https://github.com/lightarrives/ReadyAgent"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def api(path, *, raw=False):
    data = subprocess.check_output(["gh", "api", "repos/{owner}/{repo}/" + path])
    return data if raw else json.loads(data)


def digest(data):
    return "sha256:" + hashlib.sha256(data).hexdigest()


def source(path, commit):
    data = api(f"contents/{path}?ref={commit}")
    return base64.b64decode(data["content"])


def prepare(tag, commit, filename):
    manifest = source(APP / "pubspec.yaml", commit)
    version = re.search(rb"^version: (\d+\.\d+\.\d+)\+([1-9]\d*)\s*$", manifest, re.M)
    require(version and version[1].decode() == tag[1:], "Unexpected source version")
    require(source(PUBLIC, commit).strip() == PUBLIC.read_bytes().strip(), "Update public key changed")
    # Only the version data comes from the tag. Both signing scripts come from main.
    (APP / "pubspec.yaml").write_bytes(manifest)
    artifact = os.environ["ARTIFACT_ID"]
    require(artifact.isdigit(), "Missing artifact ID")
    endpoint = f"actions/artifacts/{artifact}"
    info = api(endpoint)
    policy = os.environ["SIGNPATH_POLICY"]
    require(policy in ("pending", "release-signing"), "Not a release signing policy")
    suffix = "-authenticode" if policy == "release-signing" else ""
    require(str(info["workflow_run"]["id"]) == os.environ["GITHUB_RUN_ID"]
            and info["name"] == filename[:-4] + suffix, "Wrong build artifact")
    data = api(endpoint + "/zip", raw=True)
    require(digest(data) == info["digest"], "Artifact digest mismatch")
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        require(sorted(archive.namelist()) == [filename, "SHA256SUMS"], "Unexpected artifact contents")
        exe = archive.read(filename)
        checksum = f"{hashlib.sha256(exe).hexdigest()}  {filename}\n".encode()
        require(exe.startswith(b"MZ") and archive.read("SHA256SUMS") == checksum, "Bad Windows installer")
    OUT.mkdir()
    (OUT / filename).write_bytes(exe)
    (OUT / SUMS).write_bytes(checksum)


def windows_changes(version, commit):
    # Use only the release tag's explicitly scoped, user-facing Windows bullets.
    log = source(Path("CHANGELOG.md"), commit).decode("utf-8-sig").replace("\r\n", "\n")
    entry = re.search(rf"^## ReadyAgent {re.escape(version)} *\n(.*?)(?=^## |\Z)", log, re.M | re.S)
    if entry:
        section = re.search(r"^### Windows 更新 *\n(.*?)(?=^### |\Z)", entry[1], re.M | re.S)
        if section:
            bullets = [line for line in section[1].splitlines() if line.startswith("- ")]
            if bullets:
                return "\n".join(bullets)
    return "- 可在 ReadyAgent 侧栏下载并安装本次更新，也可以在上方下载 Windows x64 安装包。"


def windows_notes(body, tag, commit, filename, sha):
    """Merge the Windows row and section without regenerating the Mac release."""
    version, url = tag[1:], f"{REPO}/releases/download/{tag}"
    size = (OUT / filename).stat().st_size
    item = ET.parse(OUT / FEED).find("channel/item")
    build = item.findtext("{*}version", "")
    enclosure = item.find("enclosure")
    require(build.isdigit() and item.findtext("{*}shortVersionString") == version and enclosure is not None
            and enclosure.get("url") == f"{url}/{filename}" and enclosure.get("length") == str(size),
            "Windows feed does not match installer")
    mode = "包含强制升级要求" if item.find("{*}criticalUpdate") is not None else "支持普通升级"
    signature = ("安装包已由 SignPath Foundation 签名。"
                 if os.environ["SIGNPATH_POLICY"] == "release-signing" else "")
    details = (f"Windows x64 构建号为 {build}，{mode}。{signature}"
               f"[Windows 源码提交 {commit[:7]}]({REPO}/commit/{commit}) · "
               f"[签名更新清单]({url}/{FEED})\n\nWindows 安装包 SHA-256\n\n`{sha}`")

    newline = "\r\n" if "\r\n" in body else "\n"
    text = body.replace("\r\n", "\n")
    table = re.search(r"^\| *平台 *\| *架构 *\| *(?:安装包|下载) *\| *(大小 *\|)? *\n"
                      r"\|[-: |]+\| *\n((?:\|[^\n]*\| *\n?)*)", text, re.M)
    link = f"{url}/{filename}"
    if table and not table[1]:  # Three-column layout used by 1.0.21.
        row = f"| Windows | x64 | [下载 EXE（{size / 1_000_000:.2f} MB）]({link}) |"
    else:
        row = f"| Windows | x64 | [下载 EXE]({link}) | {size / 2**20:.2f} MiB |"
    if table:
        rows = re.sub(r"^\| *Windows *\| *x64 *\|.*(?:\n|$)", "", table[2], flags=re.M)
        text = text[:table.start(2)] + row + "\n" + rows + text[table.end(2):]
    else:
        heading = f"## 下载 ReadyAgent {version}"
        block = f"| 平台 | 架构 | 安装包 | 大小 |\n| --- | --- | --- | ---: |\n{row}"
        if heading in text.splitlines():
            text = text.replace(heading, heading + "\n\n" + block, 1)
        else:
            text = f"{heading}\n\n{block}\n\n{text}"

    section = re.search(r"^## Windows 更新 *$(.*?)(?=^## |\Z)", text, re.M | re.S)
    if section:
        # Keep human-written release notes. Replace only the standard build and checksum lines.
        content = re.sub(r"^Windows x64 构建号为 [^\n]*\[签名更新清单\]\([^)]+\) *\n*"
                         r"Windows 安装包 SHA-256 *\n+`[0-9a-fA-F]{64}`", "", section[1], flags=re.M).strip()
        start, end = section.span()
    else:
        mac = re.search(r"^## macOS 更新 *$", text, re.M)
        start = end = mac.start() if mac else len(text)
        content = ""
    changes = content or windows_changes(version, commit)
    block = f"## Windows 更新\n\n{changes}\n\n{details}"
    prefix = text[:start]
    if prefix and not prefix.endswith("\n\n"):
        prefix += "\n" if prefix.endswith("\n") else "\n\n"
    policies = [("Code signing policy", "CODE_SIGNING.md"), ("隐私政策", "PRIVACY.md")]
    missing = [f"[{label}]({REPO}/blob/main/docs/{doc})" for label, doc in policies
               if f"{REPO}/blob/main/docs/{doc}" not in text]
    if missing:
        prefix += " · ".join(missing) + "\n\n"
    return (prefix + block + ("\n\n" if text[end:] else "\n") + text[end:]).replace("\n", newline)


def update_notes(release_id, tag, commit, filename, expected):
    path = f"releases/{release_id}"
    # Mac uploads and edits may have completed while the Windows installer was building.
    release = api(path)
    require(release["tag_name"] == tag and not any(release.get(k) for k in
            ("draft", "prerelease", "immutable")), "Release no longer editable")
    uploaded = {a["name"]: a.get("digest") for a in release["assets"] if a["state"] == "uploaded"}
    require(all(uploaded.get(k) == v for k, v in expected.items()), "Windows assets changed")
    body = release.get("body") or ""
    notes = windows_notes(body, tag, commit, filename, expected[filename].removeprefix("sha256:"))
    if notes == body:
        return
    require((api(path).get("body") or "") == body, "Release notes changed, retry publication")
    subprocess.run(["gh", "api", "--method", "PATCH", "repos/{owner}/{repo}/" + path,
                    "--input", "-", "--silent"], input=json.dumps({"body": notes}).encode(), check=True)
    require(api(path).get("body") == notes, "Windows release notes verification failed")
    print("Verified Windows release notes", tag)


def main():
    tag, commit = os.environ["RELEASE_TAG"], os.environ["SOURCE_COMMIT"]
    require(re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag), "Invalid tag")
    require(re.fullmatch(r"[0-9a-f]{40}", commit)
            and api(f"commits/refs/tags/{tag}")["sha"] == commit, "Tag moved")
    release = api(f"releases/tags/{tag}")
    require(release["tag_name"] == tag and not any(release.get(k) for k in
            ("draft", "prerelease", "immutable")), "Expected an editable, published stable release")
    filename = f"ReadyAgent_{tag[1:]}_windows_x64.exe"
    if sys.argv[1] == "prepare":
        prepare(tag, commit, filename)
        return
    require(sys.argv[1] == "publish", "Unknown operation")
    # Preflight all names before uploading. The feed goes last, after checking
    # the uploaded EXE. An interrupted upload can resume with identical bytes.
    assets = {a["name"]: a for a in release["assets"]}
    names = [SUMS, filename, FEED]
    expected = {name: digest((OUT / name).read_bytes()) for name in names}
    for name in names:
        if name in assets:
            require(assets[name]["state"] == "uploaded" and assets[name]["digest"] == expected[name],
                    f"Refusing to replace {name}")
    for name in names:
        if name not in assets:
            subprocess.run(["gh", "release", "upload", tag, str(OUT / name)], check=True)
            updated = api(f"releases/{release['id']}")
            require(any(a["name"] == name and a["state"] == "uploaded" and a["digest"] == expected[name]
                        for a in updated["assets"]), f"Upload verification failed for {name}")
        print(name, expected[name])
    update_notes(release["id"], tag, commit, filename, expected)


if __name__ == "__main__":
    main()
