"""Review and pin a package for the next bridge build. No uploads or signing keys."""
import argparse
import json
import re
import shutil
import tempfile
from pathlib import Path
from package import digest


def update(entries, release):
    target = release["Platform"], release["Arch"]
    if target not in {("windows", "x64"), ("macos", "arm64"), ("macos", "x64")}:
        raise ValueError("unsupported target")
    if target[0] == "windows" and (not release.get("Signer") or not re.fullmatch(
            r"[0-9a-f]{64}", release.get("Inventory", ""))):
        raise ValueError("missing Windows signer or inventory")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", release["Version"]):
        raise ValueError("invalid version")
    def version(item):
        return tuple(map(int, item["Version"].split(".")))
    result = []
    for item in entries:
        if (item["Platform"], item["Arch"]) != target:
            result.append(item)
        elif version(item) > version(release):
            raise ValueError("refusing downgrade")
    return result + [release]


def local_mac_lock(lock):
    # A change in the production lock automatically retires this local pin.
    return lock.parents[4] / "output" / "claude-zh" / (digest(lock) + ".json")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("stage", type=Path)
    parser.add_argument("--preload", action="store_true", help="also copy the ZIP to this test user's offline cache")
    args = parser.parse_args()
    lock = Path(__file__).resolve().parents[2] / "internal/install/claude_zh_releases.json"
    release = json.loads((args.stage / "release.json").read_bytes())
    archive = args.stage / "claude-zh-offline.zip"
    if release["Size"] != archive.stat().st_size or digest(archive) != release["SHA256"]:
        raise ValueError("ZIP does not match release.json")
    entries = update(json.loads(lock.read_bytes()), release)
    if args.preload:
        support = "Library/Application Support" if release["Platform"] == "macos" else "AppData/Local"
        cache = Path.home() / support / "com.lightarrives.readyagent/local-coding-tools/claude-zh"
        cache.mkdir(mode=0o700, parents=True, exist_ok=True)
        path = cache / (release["SHA256"] + ".zip")
        if not path.exists():
            with archive.open("rb") as src, path.open("xb") as dst:
                shutil.copyfileobj(src, dst)
        if digest(path) != release["SHA256"]:
            raise ValueError("local cache mismatch")
        print(path)
        if release["Platform"] == "macos":
            lock = local_mac_lock(lock)
            lock.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=lock.parent, encoding="utf8", delete=False) as tmp:
        tmp.write(json.dumps(entries, indent=2) + "\n")
    Path(tmp.name).replace(lock)
    print(lock)


if __name__ == "__main__":
    main()
