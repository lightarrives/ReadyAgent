"""Isolated checks for Windows signing and publication. No tokens or network."""
import base64
import hashlib
import importlib.util
import io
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


class PublishTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(root)
        self.enterContext(patch.dict(os.environ, RELEASE_TAG=TAG, SOURCE_COMMIT=COMMIT,
                                     ARTIFACT_ID="91", GITHUB_RUN_ID="57"))
        self.enterContext(patch.object(publisher, "api", self.api))
        self.assets = []
        self.commit = COMMIT
        self.run_id = 57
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
            return {"tag_name": TAG, "assets": list(self.assets), "id": 33}
        if path.startswith("contents/"):
            data = publisher.PUBLIC.read_bytes() if str(publisher.PUBLIC) in path else b"version: 1.2.3+12301\n"
            return {"content": base64.b64encode(data)}
        if path == "actions/artifacts/91":
            return {"workflow_run": {"id": self.run_id}, "name": FILENAME[:-4],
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

        def upload(args, check):
            path = Path(args[-1])
            self.assertEqual(args[:-1], ["gh", "release", "upload", TAG])
            self.assets.append({"name": path.name, "digest": publisher.digest(path.read_bytes()),
                                "state": "uploaded"})

        with patch.object(subprocess, "run", upload):
            self.invoke("publish")
            self.invoke("publish")
            self.assertEqual([a["name"] for a in self.assets], [publisher.SUMS, FILENAME, publisher.FEED])
            self.assets[-1]["digest"] = "different"
            with self.assertRaisesRegex(SystemExit, "Refusing"):
                self.invoke("publish")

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

    def test_foreign_artifact_and_changed_tag(self):
        self.run_id = 123
        with self.assertRaisesRegex(SystemExit, "Wrong build"):
            self.invoke("prepare")
        self.commit = "b" * 40
        with self.assertRaisesRegex(SystemExit, "Tag moved"):
            self.invoke("prepare")

    def test_rotated_key_source_uses_existing_release(self):
        # Do not accidentally rebuild from the Mac tag or create a second release.
        with patch.dict(os.environ, RELEASE_TAG="v1.0.22"), \
                patch.object(publisher, "api", side_effect=[
                    {"sha": COMMIT}, {"tag_name": "v1.0.22"}
                ]) as api, patch.object(publisher, "prepare") as prepare:
            self.invoke("prepare")
            self.assertEqual([c.args[0] for c in api.call_args_list], [
                "commits/refs/tags/v1.0.22-windows", "releases/tags/v1.0.22"
            ])
            prepare.assert_called_once_with("v1.0.22", COMMIT, "ReadyAgent_1.0.22_windows_x64.exe")


if __name__ == "__main__":
    unittest.main()
