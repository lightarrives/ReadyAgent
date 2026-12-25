import json
import sys
import tempfile
from prepare import check_offline_resources, isolate_mac_profile
import unittest
import zipfile
from pathlib import Path
from localize import translate
from lock import local_mac_lock, update
from package import BUNDLE, mac_sizes, check_mac_identity, windows_zip


class LocalizedReleaseTests(unittest.TestCase):
    def test_windows_requires_complete_preseed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ["claude-code/linux-x64.zst", "claude-code/win32-x64.zst",
                         "vm_bundle/initrd.zst", "vm_bundle/vmlinuz.zst", "vm_bundle/rootfs.vhdx.zst"]:
                path = root / name
                path.parent.mkdir(exist_ok=True)
                path.write_bytes(b"fixture")
            check_offline_resources(root, False, "x64")
            path.write_bytes(b"")
            with self.assertRaisesRegex(ValueError, "rootfs.vhdx"):
                check_offline_resources(root, False, "x64")
            path.write_bytes(b"fixture")
            (root / "claude-code/win32-x64.zst").unlink()
            with self.assertRaisesRegex(ValueError, "win32-x64"):
                check_offline_resources(root, False, "x64")

    @unittest.skipUnless(sys.platform == "win32", "Windows Authenticode")
    def test_unsigned_windows_launcher_never_creates_archive(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "app").mkdir()
            (root / "app/ClaudeZH.exe").write_bytes(b"unsigned fixture")
            archive = root / "claude-zh-offline.zip"
            with self.assertRaisesRegex(ValueError, r"Authenticode verification failed \((NotSigned|UnknownError|NotSupportedFileFormat)\)"):
                windows_zip(root, archive, "Test")
            self.assertFalse(archive.exists())

    def test_separate_mac_storage(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "package.json"
            path.write_text(json.dumps(dict(productName="Claude", name="@ant/desktop", version="19")))
            isolate_mac_profile(root)
            package = json.loads(path.read_text())
            self.assertEqual(package["productName"] + "-3p", "ReadyAgent Claude-3p")
            self.assertEqual(package["version"], "19")
            with self.assertRaises(ValueError):
                isolate_mac_profile(root)

    def test_mac_packaging_checks_final_product(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "app.asar"
            for name in ("Claude", "ReadyAgent Claude"):
                pkg = json.dumps({"productName": name}).encode()
                header = json.dumps({"files": {"package.json": {"offset": "0", "size": len(pkg)}}}).encode()
                archive.write_bytes(bytes(4) + (8 + len(header)).to_bytes(4, "little")
                                    + bytes(4) + len(header).to_bytes(4, "little") + header + pkg)
                if name == "Claude":
                    with self.assertRaises(ValueError):
                        check_mac_identity(archive)
                else:
                    check_mac_identity(archive)

    def test_translation_requires_original_id_and_text(self):
        raw = 'i("Or sign in with Claude.ai","a2X9W+shB4")'
        self.assertNotEqual(translate(raw), raw)
        for text in (raw.replace("Or", "Now"), raw.replace("a2X9", "a3X9"),
                     'i("Other {dynamic}","GA59gdsW94")'):
            self.assertEqual(translate(text), text)

    def test_gateway_placeholder_survives(self):
        raw = 'i("Claude is set up to run through {provider} using the configuration saved on this device.","GA59gdsW94")'
        self.assertNotEqual(translate(raw), raw)
        self.assertEqual(translate(raw).count("{provider}"), 1)

    def test_local_mac_lock_does_not_modify_public_lock(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "apps/readyagent-local-bridge/internal/install/claude_zh_releases.json"
            source.parent.mkdir(parents=True)
            source.write_text("[]")
            local = local_mac_lock(source)
            self.assertEqual(local.parent, root / "output/claude-zh")
            self.assertEqual(source.read_text(), "[]")
            source.write_text('[{"Version":"20.1.1"}]')
            self.assertNotEqual(local_mac_lock(source), local)

    def test_mac_size_counts_uncompressed_data(self):
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "fixture.zip"
            with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
                z.writestr(BUNDLE + "/Contents/Resources/preseed/vm_bundle/rootfs.img.zst", b"a" * 2048)
                z.writestr(BUNDLE + "/Contents/Info.plist", b"abc")
            self.assertEqual(mac_sizes(archive), dict(ExpandedSize=2051, RootFSSize=2048))

    def test_locks_are_independent(self):
        arm = dict(Platform="macos", Arch="arm64", Version="19.56994.1")
        intel = dict(arm, Arch="x64")
        windows = dict(intel, Platform="windows", Signer="sample", Inventory="a"*64)
        entries = update([arm, intel], windows)
        self.assertEqual(update(entries, windows), entries)
        for invalid in [dict(windows, Signer=""), dict(windows, Arch="arm64"),
                        dict(arm, Version="19.123.9")]:
            with self.assertRaises(ValueError):
                update(entries, invalid)


if __name__ == "__main__":
    unittest.main()
