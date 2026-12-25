"""Build a private, unsigned staging tree. Never mutate the source installation."""
import argparse
import hashlib
import json
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

from localize import localize

PRODUCT = "ReadyAgent Claude"
BUNDLE = PRODUCT + ".app"
ID = "com.lightarrives.readyagent.claudezh"


def run(*cmd):
    subprocess.run(cmd, check=True)


def copy(src, dst):
    if sys.platform == "darwin":
        run("ditto", "--norsrc", src, dst)
    elif src.is_dir():
        shutil.copytree(src, dst, dirs_exist_ok=True)
    else:
        shutil.copy2(src, dst)


def isolate_mac_profile(native):
    # Electron derives both the default userData directory and the Safe
    # Storage service from productName before the main JS entry point.
    # Claude adds "-3p" to userData when it finds the gateway library.
    path = native / "package.json"
    metadata = json.loads(path.read_bytes())
    if metadata.get("productName") != "Claude" or metadata.get("name") != "@ant/desktop":
        raise ValueError("unexpected Claude identity, review profile routing")
    metadata.update(productName=PRODUCT, desktopName=ID + ".desktop")
    path.write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf8")


def mac_info(app, version):
    path = app / "Contents/Info.plist"
    info = plistlib.loads(path.read_bytes())
    info.update(CFBundleExecutable="ClaudeZH", CFBundleName=PRODUCT, CFBundleDisplayName=PRODUCT,
                CFBundleIdentifier=ID, CFBundleShortVersionString=version, CFBundleVersion=version)
    for name in ("app.asar", "ion-dist.asar"):
        with (app / "Contents/Resources" / name).open("rb") as f:
            size = int.from_bytes(f.read(16)[12:16], "little")
            header = f.read(size)
            if not json.loads(header)["files"]:
                raise ValueError("invalid ASAR")
            info.setdefault("ElectronAsarIntegrity", {})["Resources/" + name] = {
                "algorithm": "SHA256", "hash": hashlib.sha256(header).hexdigest()}
    path.write_bytes(plistlib.dumps(info))


def check_offline_resources(seed, mac, arch):
    required = ["claude-code/linux-" + arch + ".zst", "vm_bundle/initrd.zst", "vm_bundle/vmlinuz.zst"]
    required += (["claude-code/darwin-" + arch + ".tar.zst", "vm_bundle/rootfs.img.zst", "vm_bundle/initrd-micro.zst"]
                 if mac else ["claude-code/win32-x64.zst", "vm_bundle/rootfs.vhdx.zst"])
    for name in required:
        path = seed / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"incomplete offline installer, missing or invalid preseed/{name}")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("source", type=Path, help="Mounted Claude.app or registered offline MSIX installation directory")
    p.add_argument("electron", type=Path, help="verified stock Electron distribution")
    p.add_argument("output", type=Path)
    p.add_argument("--version", required=True)
    p.add_argument("--arch", choices=["arm64", "x64"], required=True)
    p.add_argument("--asar", type=Path, required=True, help="@electron/asar CLI JS entry")
    args = p.parse_args()
    mac = sys.platform == "darwin"
    if not mac and (sys.platform != "win32" or args.arch != "x64"):
        p.error("run on macOS or Windows x64")
    src, runtime, out = args.source.resolve(), args.electron.resolve(), args.output.resolve()
    if out.exists() or any(base in out.parents for base in (src, runtime)):
        p.error("use an unused staging directory outside the inputs")
    if (runtime / "version").read_text().strip() != "45.8.2":
        p.error("verify Electron compatibility before changing the runtime")
    if mac:
        run("codesign", "--verify", "--deep", "--strict", '-R=anchor apple generic and identifier "com.anthropic.claudefordesktop" and certificate leaf[subject.OU] = "Q6L2SF6YDW"', src)
        run("lipo", "-verify_arch", "arm64" if args.arch == "arm64" else "x86_64", runtime / "Electron.app/Contents/MacOS/Electron")
    else:
        with (runtime / "electron.exe").open("rb") as binary:
            binary.seek(0x3c)
            binary.seek(int.from_bytes(binary.read(4), "little"))
            if binary.read(6) != bytes.fromhex("504500006486"):
                p.error("expected Windows x64 Electron")
        run("powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
            "$p=@(Get-AppxPackage -Name Claude | Where-Object { $_.InstallLocation -eq '" +
            str(src).replace("'", "''") + "' -and $_.Status -eq 'Ok' -and $_.PackageFamilyName -eq 'Claude_pzs8sxrjxfjjc' -and $_.SignatureKind -in 'Developer','Enterprise','Store' }); if ($p.Count -ne 1) { exit 1 }")
    resources = src / ("Contents/Resources" if mac else "app/resources")
    check_offline_resources(resources / "preseed", mac, args.arch)
    out.mkdir(mode=0o700)
    app = out / (BUNDLE if mac else "app")
    native, web = out / "native", out / "web"
    asar = ["node", args.asar.resolve()]
    for name, dest in [("app.asar", native), ("ion-dist.asar", web)]:
        run(*asar, "extract", resources / name, dest)
    localize(native, web, args.version)
    copy(runtime / "Electron.app" if mac else runtime, app)
    dest = app / ("Contents/Resources" if mac else "resources")
    if mac:
        isolate_mac_profile(native)
        # Electron detects a development build by the executable name.
        (app / "Contents/MacOS/Electron").rename(app / "Contents/MacOS/ClaudeZH")
        for helper in (src / "Contents/Helpers").iterdir():
            if helper.is_file():
                copy(helper, app / "Contents/Helpers" / helper.name)
        for lib in ("libPointerGuard.dylib", "libScriptText.dylib"):
            copy(src / "Contents/Frameworks" / lib, app / "Contents/Frameworks" / lib)
        for name in ("LICENSE", "LICENSES.chromium.html"):
            copy(runtime / name, dest / ("LICENSE.Electron" if name == "LICENSE" else name))
    else:
        (app / "electron.exe").rename(app / "ClaudeZH.exe")
    for file in resources.iterdir():
        if file.name.endswith((".lproj", ".asar", ".asar.unpacked")):
            continue
        copy(file, dest / file.name)
    copy(Path(__file__).with_name("LICENSE.translation"), dest / "LICENSE.translation")
    run(*asar, "pack", native, dest / "app.asar", "--unpack", "{*.exe,*.dll,*.node,*.dylib,spawn-helper,github-mcp-server}")
    run(*asar, "pack", web, dest / "ion-dist.asar")
    if mac:
        mac_info(app, args.version)
    (out / "candidate.json").write_text(json.dumps(dict(Platform="macos" if mac else "windows",
                                                       Arch=args.arch, Version=args.version)))
    print(app)


if __name__ == "__main__":
    main()
