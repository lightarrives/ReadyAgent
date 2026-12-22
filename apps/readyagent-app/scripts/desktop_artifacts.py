"""Shared, side-effect-free release checks. Only public keys are required."""

import base64
import hashlib
import plistlib
import re
from pathlib import Path
from xml.etree import ElementTree as ET

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

APP = Path(__file__).resolve().parents[1]
ROOT = APP.parents[1]
REPO = "lightarrives/ReadyAgent"
WEB = "https://github.com/" + REPO
R2 = "https://downloads.lightarrives.com/"
CDN = "https://file.zbwork.cn/readyagent/desktop/"
NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
MAC = ("arm64", "x64")
TARGETS = (*MAC, "windows")
WIN_SUM = "SHA256SUMS-windows-x64"
MAC_SUM = "SHA256SUMS"
VERSION = r"(?:0|[1-9]\d{0,7})(?:\.(?:0|[1-9]\d{0,7})){2}"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def number(version):
    require(re.fullmatch(VERSION, version), "Invalid version")
    return tuple(map(int, version.split(".")))


def sha(data):
    return hashlib.sha256(data).hexdigest()


def key_for(target):
    if target == "windows":
        raw = (APP / "windows/packaging/ed25519-public-key.txt").read_text().strip()
    else:
        raw = plistlib.loads((APP / "macos/Runner/Info.plist").read_bytes())["SUPublicEDKey"]
    return Ed25519PublicKey.from_public_bytes(base64.b64decode(raw, validate=True))


def feed(target):
    return "appcast-" + ("windows-x64" if target == "windows" else "macos-" + target) + ".xml"


def filename(version, target):
    suffix = "windows_x64.exe" if target == "windows" else f"macos_{target}.dmg"
    return f"ReadyAgent_{version}_{suffix}"


def names(version, targets):
    return (
        [filename(version, t) for t in targets]
        + [feed(t) for t in targets]
        + ([MAC_SUM] if "arm64" in targets else [])
        + ([WIN_SUM] if "windows" in targets else [])
    )


def verify_feed(xml, data, target, version, build, url):
    items = ET.fromstring(xml).findall("channel/item")
    require(len(items) == 1 and len(items[0].findall("enclosure")) == 1, f"Ambiguous {feed(target)}")
    item = items[0]
    enc = item.find("enclosure")
    require(
        item.findtext(NS + "version") == str(build)
        and item.findtext(NS + "shortVersionString") == version
        and enc.get("url") == url
        and enc.get("length") == str(len(data)),
        f"Wrong version, build, URL or size in {feed(target)}",
    )
    if target == "windows":
        require(
            data.startswith(b"MZ")
            and "/READYAGENTUPDATE=1" in enc.get(NS + "installerArguments", "").split(),
            "Invalid Windows installer/update mode",
        )
    sig = enc.get(NS + "edSignature", "")
    try:
        key_for(target).verify(base64.b64decode(sig, validate=True), data)
    except (InvalidSignature, ValueError) as exc:
        raise ValueError(f"Invalid Ed25519 signature: {target}") from exc
    return sig


def verify_sums(content, expected):
    lines = content.decode("utf-8-sig").splitlines()
    require(
        sorted(lines) == sorted(f"{digest}  {name}" for name, digest in expected.items()),
        "Checksum file does not match installers: " + ", ".join(expected),
    )


def index(release):
    assets = {a["name"]: a for a in release["assets"]}
    require(len(assets) == len(release["assets"]), "Duplicate asset name")
    return assets


def asset_lock(release, required):
    assets = index(release)
    missing = [name for name in required if name not in assets]
    require(not missing, "Missing GitHub assets: " + ", ".join(missing))
    locked = {}
    for name in required:
        a = assets[name]
        require(
            a["state"] == "uploaded"
            and a["size"] > 0
            and re.fullmatch(r"sha256:[0-9a-f]{64}", a.get("digest") or "")
            and (
                release["draft"]
                or a["browser_download_url"] == f"{WEB}/releases/download/{release['tag_name']}/{name}"
            ),
            "Invalid GitHub asset: " + name,
        )
        locked[name] = {k: a[k] for k in ("id", "size", "digest")}
    return locked


def verify_release(release, version, build, commit, fetch):
    base = f"{WEB}/releases/download/v{version}/"
    assets = asset_lock(release, names(version, TARGETS))

    def read(name):
        data = fetch(base + name, assets[name]["size"])
        require(
            len(data) == assets[name]["size"] and "sha256:" + sha(data) == assets[name]["digest"],
            "GitHub asset digest mismatch: " + name,
        )
        return data

    result = {}
    checks = {MAC_SUM: {}, WIN_SUM: {}}
    for t in TARGETS:
        name = filename(version, t)
        data = read(name)
        xml = read(feed(t))
        sig = verify_feed(xml, data, t, version, build, base + name)
        digest = sha(data)
        checks[WIN_SUM if t == "windows" else MAC_SUM][name] = digest
        path = f"v{version}/{digest}/{name}"
        result[t] = dict(
            channel=dict(
                version=version, size=len(data), path=path, assetId=assets[name]["id"], sha256=digest
            ),
            signature=sig,
            feedSha256=sha(xml.replace((base + name).encode(), (CDN + path).encode())),
        )
        del data
    for name, sums in checks.items():
        verify_sums(read(name), sums)
    body = (release.get("body") or "").replace("\r\n", "\n")
    section = re.search(r"^## Windows 更新 *\n(.*?)(?=^## |\Z)", body, re.M | re.S)
    row = re.findall(r"^\| *Windows *\| *x64 *\|.*$", body, re.M)
    win = result["windows"]["channel"]
    require(
        len(row) == 1
        and base + filename(version, "windows") in row[0]
        and (f"{win['size'] / 2**20:.2f} MiB" in row[0] or f"{win['size'] / 1e6:.2f} MB" in row[0])
        and section
        and re.search(r"^- \S", section[1], re.M)
        and all(
            s in section[1]
            for s in [f"构建号为 {build}，", win["sha256"], base + feed("windows"), WEB + "/commit/" + commit]
        ),
        "Windows download row or release notes incomplete for this commit",
    )
    return dict(
        releaseId=release["id"], version=version, build=build, commit=commit, assets=assets, targets=result
    )


def check_cdn(plan, fetch, channel):
    for t, expected in plan["targets"].items():
        c = expected["channel"]
        require(channel(CDN, t) == c, f"OSS channel mismatch: {t}")
        xml = fetch(CDN + feed(t), 65536)
        require(sha(xml) == expected["feedSha256"], f"OSS appcast changed: {t}")
        url = CDN + c["path"]
        data = fetch(url, c["size"])
        require(len(data) == c["size"] and sha(data) == c["sha256"], f"OSS digest mismatch: {t}")
        sig = verify_feed(xml, data, t, plan["version"], plan["build"], url)
        require(sig == expected["signature"], f"OSS signature changed: {t}")
        del data
        print("Verified CDN", t, c["size"], c["sha256"], flush=True)
