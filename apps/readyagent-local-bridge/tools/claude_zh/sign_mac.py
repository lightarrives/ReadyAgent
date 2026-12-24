"""Sign a new prepare.py staging tree. Notarization is a separate publication step."""
import argparse
import os
import plistlib
import re
import subprocess
import tempfile
from pathlib import Path
from prepare import BUNDLE, ID, run

TEAM = "NUHSLZ4RU4"


def sign_tree(base, temporary):
    info = plistlib.loads((base / "Contents/Info.plist").read_bytes())
    if base.is_symlink() or info["CFBundleIdentifier"] != ID or base.name != BUNDLE:
        raise ValueError("expected a managed build")
    identities = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"]).decode()
    identity, = re.findall(r'([A-F0-9]{40}) "Developer ID Application: [^"]+ \(' + TEAM + r'\)"', identities)

    def sign(path):
        if path.is_symlink() or not path.resolve().is_relative_to(base.resolve()):
            raise ValueError("external signing path")
        opts = []
        ent = {}
        if path == base or path.name == "Electron Helper.app":
            ent["com.apple.security.virtualization"] = True
        if path == base or path.name in ("Electron Helper.app", "Electron Helper (Renderer).app"):
            ent["com.apple.security.cs.allow-jit"] = True
        if ent:
            profile = Path(temporary) / "entitlements.plist"
            profile.write_bytes(plistlib.dumps(ent))
            opts = ["--entitlements", profile]
        run("codesign", "--force", "--sign", identity, "--timestamp", "--options", "runtime", *opts, path)

    bundles = [p for p in base.rglob("*") if p.suffix in (".app", ".framework")
               and p.is_dir() and not p.is_symlink()] + [base]
    mains = set()
    for bundle in bundles:
        app = bundle.suffix == ".app"
        content = bundle / ("Contents" if app else "Versions/Current")
        plist = content / ("Info.plist" if app else "Resources/Info.plist")
        name = plistlib.loads(plist.read_bytes()).get("CFBundleExecutable", bundle.stem)
        mains.add(((content / "MacOS" if app else content) / name).resolve())
    for file in base.rglob("*"):
        if file.is_symlink() or not file.is_file() or file.resolve() in mains:
            continue
        with file.open("rb") as f:
            if f.read(4).hex() in ("cffaedfe", "cafebabe", "feedfacf", "cafebabf"):
                sign(file)
    for bundle in sorted(bundles, key=lambda x: -len(x.parts)):
        sign(bundle)
    run("codesign", "--verify", "--deep", "--strict", f'-R=anchor apple generic and identifier "{ID}" and certificate leaf[subject.OU] = "{TEAM}"', base)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("stage", type=Path)
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as tmp:
        sign_tree(parser.parse_args().stage / BUNDLE, tmp)
