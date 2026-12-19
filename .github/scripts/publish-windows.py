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
import zipfile

APP = Path("apps/readyagent-app")
PUBLIC = APP / "windows/packaging/ed25519-public-key.txt"
OUT = Path("output")
FEED = "appcast-windows-x64.xml"
SUMS = "SHA256SUMS-windows-x64"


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
    require(str(info["workflow_run"]["id"]) == os.environ["GITHUB_RUN_ID"]
            and info["name"] == filename[:-4], "Wrong build artifact")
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


def main():
    tag, commit = os.environ["RELEASE_TAG"], os.environ["SOURCE_COMMIT"]
    require(re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag), "Invalid tag")
    # The existing Mac release predates the Windows-only signing key change.
    source_tag = "v1.0.22-windows" if tag == "v1.0.22" else tag
    require(re.fullmatch(r"[0-9a-f]{40}", commit)
            and api(f"commits/refs/tags/{source_tag}")["sha"] == commit, "Tag moved")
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


if __name__ == "__main__":
    main()
