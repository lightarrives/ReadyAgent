"""Isolated checks for Windows signing and publication. No tokens or network."""
import base64
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET
import zipfile

HERE = Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("publisher", HERE / "publish-windows.py")
publisher = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(publisher)
TAG = "v1.2.3"
COMMIT = "a" * 40
FILENAME = "ReadyAgent_1.2.3_windows_x64.exe"
EXE = b"MZ fixture only"
MAC = """## 下载 ReadyAgent 1.2.3

| 平台 | 架构 | 安装包 | 大小 |
| --- | --- | --- | ---: |
| macOS | Apple Silicon（M 系列） | [下载 DMG](arm64.dmg) | 118.87 MiB |
| macOS | Intel（x64） | [下载 DMG](intel.dmg) | 129.11 MiB |

下载后可用 [SHA-256 校验文件](SHA256SUMS) 核对。

## macOS 更新

- 仅适用于 Mac 的功能。

[查看本次发布的源码](source)
"""


class PublishTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(root)
        self.enterContext(patch.dict(os.environ, RELEASE_TAG=TAG, SOURCE_COMMIT=COMMIT,
                                     ARTIFACT_ID="91", GITHUB_RUN_ID="57", SIGNPATH_POLICY="pending"))
        self.enterContext(patch.object(publisher, "api", self.api))
        self.assets = []
        self.body = MAC
        self.commit = COMMIT
        self.run_id = 57
        self.artifact_name = FILENAME[:-4]
        self.zip = io.BytesIO()
        with zipfile.ZipFile(self.zip, "w") as z:
            z.writestr(FILENAME, EXE)
            z.writestr("SHA256SUMS", f"{hashlib.sha256(EXE).hexdigest()}  {FILENAME}\n")
        publisher.PUBLIC.parent.mkdir(parents=True)
        scripts = publisher.APP / "scripts"
        scripts.mkdir()
        for name in ("community_update_feed.mjs", "sign_windows_update.mjs"):
            shutil.copyfile(HERE.parents[1] / scripts / name, scripts / name)
        self.script = scripts / "community_update_feed.mjs"
        self.key = Path("fixture.pem")
        self.generate_key()

    def generate_key(self):
        subprocess.run(["node", "-e", """
          const {privateKey, publicKey} = require('node:crypto').generateKeyPairSync('ed25519');
          const fs = require('node:fs');
          fs.writeFileSync(process.argv[1], privateKey.export({type:'pkcs8', format:'pem'}), {mode:0o600});
          fs.writeFileSync(process.argv[2], publicKey.export({type:'spki', format:'der'}).subarray(-32).toString('base64'));
        """, self.key, publisher.PUBLIC], check=True)

    def api(self, path, *, raw=False):
        if path.startswith("commits/"):
            return {"sha": self.commit}
        if path.startswith("releases/"):
            return {"tag_name": TAG, "assets": list(self.assets), "id": 33, "body": self.body}
        if path == f"contents/CHANGELOG.md?ref={COMMIT}":
            return {"content": base64.b64encode("""## ReadyAgent 1.2.30
### Windows 更新
- 其他版本。
## ReadyAgent 1.2.3
### Windows 更新
- 自动同步蜂桥密钥。
### macOS 更新
- 其他平台。
""".encode())}
        if path.startswith("contents/"):
            data = publisher.PUBLIC.read_bytes() if str(publisher.PUBLIC) in path else b"version: 1.2.3+12301\n"
            return {"content": base64.b64encode(data)}
        if path == "actions/artifacts/91":
            return {"workflow_run": {"id": self.run_id}, "name": self.artifact_name,
                    "digest": publisher.digest(self.zip.getvalue())}
        if path == "actions/artifacts/91/zip" and raw:
            return self.zip.getvalue()
        self.fail(path)

    def invoke(self, step):
        with patch("sys.argv", ["publish-windows.py", step]):
            publisher.main()

    def sign(self):
        return subprocess.run(["node", self.script, publisher.OUT / FILENAME, self.key],
                              capture_output=True)

    def test_signed_release_and_retry(self):
        self.invoke("prepare")
        self.assertEqual(self.sign().returncode, 0)
        item = ET.parse(publisher.OUT / publisher.FEED).find("channel/item")
        self.assertEqual(item.findtext("{*}version"), "12301")
        self.assertTrue(item.find("enclosure").get("url").endswith(f"/{TAG}/{FILENAME}"))

        edits = []

        def upload(args, check, **kwargs):
            if args[1] == "api":
                self.assertEqual(args[2:5], ["--method", "PATCH", "repos/{owner}/{repo}/releases/33"])
                self.assertEqual([a["name"] for a in self.assets], [publisher.SUMS, FILENAME, publisher.FEED])
                payload = json.loads(kwargs["input"])
                self.assertEqual(list(payload), ["body"])
                edits.append(payload)
                self.body = payload["body"]
                return
            path = Path(args[-1])
            self.assertEqual(args[:-1], ["gh", "release", "upload", TAG])
            self.assets.append({"name": path.name, "digest": publisher.digest(path.read_bytes()),
                                "state": "uploaded"})

        with patch.object(subprocess, "run", upload):
            self.invoke("publish")
            self.invoke("publish")
            self.assertEqual(len(edits), 1)
            self.assertIn(f"| Windows | x64 | [下载 EXE]({publisher.REPO}/releases/download/{TAG}/{FILENAME}) | 0.00 MiB |", self.body)
            self.assertIn("## Windows 更新\n\n- 自动同步蜂桥密钥。", self.body)
            self.assertEqual(self.body.count(f"[Code signing policy]({publisher.REPO}/blob/main/docs/CODE_SIGNING.md)"), 1)
            self.assertEqual(self.body.count(f"[隐私政策]({publisher.REPO}/blob/main/docs/PRIVACY.md)"), 1)
            self.assertIn("构建号为 12301，支持普通升级", self.body)
            self.assertIn(f"/commit/{COMMIT}", self.body)
            self.assertIn(f"/{TAG}/{publisher.FEED}", self.body)
            self.assertIn(hashlib.sha256(EXE).hexdigest(), self.body)
            self.assertNotIn("其他", self.body)
            self.assertEqual(self.body.split("## macOS 更新")[1], MAC.split("## macOS 更新")[1])
            self.assertLess(self.body.index("| Windows"), self.body.index("| macOS"))
            self.assertEqual([a["name"] for a in self.assets], [publisher.SUMS, FILENAME, publisher.FEED])
            self.assets[-1]["digest"] = "different"
            with self.assertRaisesRegex(SystemExit, "Refusing"):
                self.invoke("publish")

    def test_existing_windows_notes_and_legacy_table(self):
        self.invoke("prepare")
        self.assertEqual(self.sign().returncode, 0)
        body = ("| 平台 | 架构 | 安装包 |\n| --- | --- | --- |\n"
                "| Windows | x64 | outdated |\n| macOS | Intel | DMG |\n\n"
                "## Windows 更新\n\n- 保留手写内容。\n\n## macOS 更新\n\n原文。\n").replace("\n", "\r\n")
        def merge(text):
            return publisher.windows_notes(text, TAG, COMMIT, FILENAME, hashlib.sha256(EXE).hexdigest())

        notes = merge(body)
        self.assertEqual(merge(notes), notes)
        partial = f"[隐私政策]({publisher.REPO}/blob/main/docs/PRIVACY.md)\r\n\r\n" + body
        self.assertEqual(merge(partial).count("/docs/PRIVACY.md"), 1)
        self.assertIn("Code signing policy", merge(partial))
        self.assertIn("下载 EXE（0.00 MB）", notes)
        self.assertEqual(notes.count("| Windows |"), 1)
        self.assertNotIn("outdated", notes)
        self.assertNotIn("蜂桥", notes)
        self.assertIn("- 保留手写内容。", notes)
        self.assertTrue(notes.endswith("## macOS 更新\r\n\r\n原文。\r\n"))
        with patch.object(publisher, "source", return_value=b""):
            blank = merge("")
            self.assertEqual(merge(blank), blank)
            self.assertIn("可在 ReadyAgent 侧栏", blank)

    def test_no_overwrite_on_concurrent_edit_or_missing_asset(self):
        self.invoke("prepare")
        self.assertEqual(self.sign().returncode, 0)
        expected = {name: publisher.digest((publisher.OUT / name).read_bytes())
                    for name in [publisher.SUMS, FILENAME, publisher.FEED]}
        with patch.object(subprocess, "run") as write:
            with self.assertRaisesRegex(SystemExit, "assets changed"):
                publisher.update_notes(33, TAG, COMMIT, FILENAME, expected)
            self.assets = [dict(name=k, state="uploaded", digest=v) for k, v in expected.items()]
            release = self.api("releases/33")
            with patch.object(publisher, "api", side_effect=[release, dict(release, body="edited")]), \
                    patch.object(publisher, "windows_changes", return_value="- Windows"), \
                    self.assertRaisesRegex(SystemExit, "notes changed"):
                publisher.update_notes(33, TAG, COMMIT, FILENAME, expected)
            write.assert_not_called()

    def test_invalid_key_never_generates_feed(self):
        self.invoke("prepare")
        self.key.unlink()
        self.assertNotEqual(self.sign().returncode, 0)
        public = publisher.PUBLIC.read_bytes()
        self.generate_key()
        publisher.PUBLIC.write_bytes(public)
        result = self.sign()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(b"BEGIN PRIVATE KEY", result.stdout + result.stderr)
        self.assertFalse((publisher.OUT / publisher.FEED).exists())

    def test_signpath_release_is_bound_to_verified_artifact(self):
        os.environ["SIGNPATH_POLICY"] = "test-signing"
        with self.assertRaisesRegex(SystemExit, "Not a release"):
            self.invoke("prepare")
        os.environ["SIGNPATH_POLICY"] = "release-signing"
        with self.assertRaisesRegex(SystemExit, "Wrong build"):
            self.invoke("prepare")
        self.artifact_name += "-authenticode"
        self.invoke("prepare")
        self.assertEqual(self.sign().returncode, 0)
        sha = hashlib.sha256(EXE).hexdigest()
        notes = publisher.windows_notes(MAC, TAG, COMMIT, FILENAME, sha)
        self.assertIn("安装包已由 SignPath Foundation 签名", notes)
        self.assertEqual(publisher.windows_notes(notes, TAG, COMMIT, FILENAME, sha), notes)

    def test_foreign_artifact_and_changed_tag(self):
        self.run_id = 123
        with self.assertRaisesRegex(SystemExit, "Wrong build"):
            self.invoke("prepare")
        self.commit = "b" * 40
        with self.assertRaisesRegex(SystemExit, "Tag moved"):
            self.invoke("prepare")


if __name__ == "__main__":
    unittest.main()
