"""Package a signed candidate and emit a reviewable lock entry, without uploading."""
import argparse
import hashlib
import json
import plistlib
import subprocess
import sys
import zipfile
from pathlib import Path

from prepare import BUNDLE, ID, PRODUCT, check_offline_resources, run
from sign_mac import TEAM


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def check_mac_identity(asar):
    # Check the actual archive, not the (possibly stale) unpacked build tree.
    with asar.open("rb") as f:
        prefix = f.read(16)
        offset = int.from_bytes(prefix[4:8], "little") + 8
        size = int.from_bytes(prefix[12:16], "little")
        if not 0 < size <= 32 << 20 or offset < 16 + size:
            raise ValueError("invalid app.asar header")
        metadata = json.loads(f.read(size))["files"]["package.json"]
        if not 0 < metadata["size"] <= 1 << 20 or metadata.get("unpacked"):
            raise ValueError("invalid package metadata")
        f.seek(offset + int(metadata["offset"]))
        if json.loads(f.read(metadata["size"]))["productName"] != PRODUCT:
            raise ValueError("refusing a build that shares Claude Safe Storage")


def mac_sizes(archive):
    # Include symlinks and all resources, even the precompressed VM images.
    with zipfile.ZipFile(archive) as z:
        expanded = sum(i.file_size for i in z.infolist())
        root = z.getinfo(BUNDLE + "/Contents/Resources/preseed/vm_bundle/rootfs.img.zst").file_size
    if not 0 < root < expanded <= 16 << 30:
        raise ValueError("invalid macOS offline resource sizes")
    return {"ExpandedSize": expanded, "RootFSSize": root}


def windows_signer(exe):
    # A child powershell.exe launched from pwsh can inherit incompatible
    # modules. Resolve the security cmdlet from Windows PowerShell itself.
    # Windows PowerShell's default pipe encoding depends on the system code
    # page. Compare the exact certificate name, including non-ASCII names.
    script = "$ErrorActionPreference='Stop'; $env:PSModulePath=$PSHOME+'\\Modules';" \
             "[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false);" \
             "$s=Get-AuthenticodeSignature -LiteralPath '" + str(exe).replace("'", "''") + "';" \
             "if ($s.Status -ne 'Valid') { Write-Output $s.Status.ToString(); exit 1 };" \
             "$s.SignerCertificate.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName,$false)"
    result = subprocess.run(["powershell.exe", "-NonInteractive", "-NoProfile", "-Command", script],
                            stdout=subprocess.PIPE, encoding="utf-8")
    if result.returncode:
        raise ValueError(f"{exe.name} Authenticode verification failed ({result.stdout.strip() or 'PowerShell error'})")
    return result.stdout.strip()


def windows_zip(stage, output, subject):
    signer = windows_signer(stage / "app/ClaudeZH.exe")
    if not subject or signer != subject:
        raise ValueError("unexpected Authenticode signer")
    # Signing the launcher alone cannot detect deleted workspace or CLI files.
    check_offline_resources(stage / "app/resources/preseed", False, "x64")
    files = {}
    with zipfile.ZipFile(output, "x", allowZip64=True) as z:
        for path in sorted((stage / "app").rglob("*")):
            if path.is_symlink() or not path.resolve().is_relative_to((stage / "app").resolve()):
                raise ValueError("unexpected link")
            if path.is_file():
                name = path.relative_to(stage).as_posix()
                files[name] = digest(path)
                z.write(path, name)
        contents = json.dumps(files, sort_keys=True).encode()
        z.writestr("inventory.json", contents)
    return {"Signer": signer, "Inventory": hashlib.sha256(contents).hexdigest()}


def package():
    p = argparse.ArgumentParser()
    p.add_argument("stage", type=Path)
    p.add_argument("--subject", help="expected Windows Authenticode signer CN")
    p.add_argument("--store", action="store_true", help="store macOS ZIP entries without recompressing for local installation")
    args = p.parse_args()
    stage = args.stage.resolve()
    output = stage / "claude-zh-offline.zip"
    if output.exists():
        p.error("refusing to replace an existing ZIP")
    entry = json.loads((stage / "candidate.json").read_bytes())
    if entry["Platform"] == "macos" and sys.platform == "darwin":
        app = stage / BUNDLE
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if info["CFBundleShortVersionString"] != entry["Version"]:
            raise ValueError("app version mismatch")
        run("codesign", "--verify", "--deep", "--strict", f'-R=anchor apple generic and identifier "{ID}" and certificate leaf[subject.OU] = "{TEAM}"', app)
        check_mac_identity(app / "Contents/Resources/app.asar")
        run("xcrun", "stapler", "validate", app)
        run("spctl", "--assess", "--type", "execute", app)
        options = ["--zlibCompressionLevel", "0"] if args.store else []
        run("ditto", "-c", "-k", *options, "--norsrc", "--keepParent", app, output)
        entry.update(mac_sizes(output))
    elif entry["Platform"] == "windows" and sys.platform == "win32":
        entry.update(windows_zip(stage, output, args.subject))
    else:
        p.error("package on the build platform")
    entry.update(SHA256=digest(output), Size=output.stat().st_size)
    (stage / "release.json").write_text(json.dumps(entry, indent=2) + "\n", encoding="utf8")
    print("readyagent/tools/claude_desktop/{Version}/{Platform}/{Arch}/{SHA256}/claude-zh-offline.zip".format(**entry))


if __name__ == "__main__":
    package()
