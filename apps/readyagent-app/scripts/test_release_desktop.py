"""Synthetic artifacts, in-memory GitHub/Actions/CDN. Never call a live service."""

from contextlib import ExitStack
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import requests
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
import base64

import desktop_actions as jobs
import desktop_artifacts as art
import release_desktop as release

V, BUILD, COMMIT = "2.3.4", 23401, "a" * 40
TAG = "v" + V
BASE = art.WEB + "/releases/download/" + TAG + "/"
STAMP = "2026-01-02T12:00:00Z"


def run(n, event="workflow_dispatch", conclusion="success", title=None):
    return dict(
        id=n,
        status="completed" if conclusion else "in_progress",
        conclusion=conclusion,
        display_title=title or "Windows x64 • " + TAG,
        event=event,
        head_branch="main",
        created_at=STAMP,
    )


class Fixture:
    def __init__(self):
        self.keys = {t: Ed25519PrivateKey.generate() for t in art.TARGETS}
        self.files, self.channels, self.cdn = {}, {}, {}
        self.release = None
        self.win, self.sync = [run(2, "release"), run(3)], [run(4, title="R2")]
        self.jobs = [dict(id=i, name=j, conclusion="success") for i, j in enumerate(("installer", "publish"))]
        self.writes = []
        self.website = Mock()
        self.busy = False
        self.pending = Mock(side_effect=lambda *args: self.busy)
        for t in art.TARGETS:
            name = art.filename(V, t)
            content = b"MZ" + name.encode()
            digest = art.sha(content)
            sig = base64.b64encode(self.keys[t].sign(content)).decode()
            self.files[name] = content
            sums = art.WIN_SUM if t == "windows" else art.MAC_SUM
            self.files[sums] = self.files.get(sums, b"") + f"{digest}  {name}\n".encode()
            self.files[art.feed(t)] = (
                f'<rss xmlns:s="{art.NS[1:-1]}"><channel><item>'
                f"<s:shortVersionString>{V}</s:shortVersionString><s:version>{BUILD}</s:version>"
                f'<enclosure url="{BASE + name}" length="{len(content)}" s:edSignature="{sig}" '
                's:installerArguments="/READYAGENTUPDATE=1"/></item></channel></rss>'
            ).encode()

    def asset(self, name):
        data = self.files[name]
        return dict(
            name=name,
            size=len(data),
            state="uploaded",
            digest="sha256:" + art.sha(data),
            id=list(self.files).index(name) + 80,
            browser_download_url=BASE + name,
        )

    def finish(self):
        r = self.release
        r["assets"] = [self.asset(n) for n in self.files]
        for t in art.TARGETS:
            name = art.filename(V, t)
            a = self.asset(name)
            digest = a["digest"][7:]
            path = f"{TAG}/{digest}/{name}"
            self.channels[t] = dict(version=V, size=a["size"], assetId=a["id"], sha256=digest, path=path)
            self.cdn[art.CDN + path] = self.files[name]
            self.cdn[art.CDN + art.feed(t)] = self.files[art.feed(t)].replace(
                (BASE + name).encode(), (art.CDN + path).encode()
            )
        win = self.channels["windows"]
        r["body"] += (
            f"\n| Windows | x64 | [EXE]({BASE + art.filename(V, 'windows')}) | 0.00 MiB |\n"
            f"## Windows 更新\n\n- Only Windows\nWindows x64 构建号为 {BUILD}，支持普通升级。"
            f"{art.WEB}/commit/{COMMIT} {BASE + art.feed('windows')} {win['sha256']}\n"
        )

    def fetch(self, url, limit):
        return self.files[url[len(BASE) :]] if url.startswith(BASE) else self.cdn[url]

    def channel(self, host, t):
        return self.channels[t]

    def pages(self, path, *args):
        if path == "releases":
            return [self.release] if self.release else []
        if path.endswith("/jobs"):
            return self.jobs
        if jobs.WIN in path:
            return self.win
        if jobs.SYNC in path:
            return self.sync
        raise AssertionError(path)

    def get(self, path, *args, **kw):
        if path.startswith("git/ref/"):
            return None
        if path.startswith("commits/"):
            return {"sha": COMMIT}
        if path == "actions/runs":
            return {"workflow_runs": [run(1)]}
        raise AssertionError(path)

    def change(self, method, path, payload=None, file=None):
        self.writes.append((method, path, payload))
        if path == "releases":
            self.release = dict(payload, assets=[], id=42)
        elif file:
            self.release["assets"].append(self.asset(file.name))
        else:
            assert path == "releases/42" and payload == {"draft": False, "make_latest": "true"}
            self.release.update(published_at=STAMP, draft=False)
            self.finish()
        return self.release


class TestRelease(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        self.out = Path(self.stack.enter_context(tempfile.TemporaryDirectory()))
        self.api = Fixture()
        self.args = SimpleNamespace(version=V, check=False, resume=False, interval=1, grace=2, timeout=6)
        self.rel = self.instance()
        self.enter = self.stack.enter_context
        self.enter(patch.object(art, "key_for", side_effect=lambda t: self.api.keys[t].public_key()))
        self.enter(patch.object(release.Release, "ensure_source"))
        self.enter(patch.object(release, "features", side_effect=lambda v, platform: f"- Only {platform}"))
        self.shell = self.enter(patch.object(release.subprocess, "run", side_effect=self.shell_run))
        self.dispatch = self.enter(patch.object(jobs, "dispatch", return_value=None))
        self.now = 0
        self.enter(patch.object(jobs.time, "monotonic", side_effect=lambda: self.now))
        self.enter(patch.object(jobs.time, "sleep", side_effect=self.tick))
        self.actions = jobs.Actions(
            self.api,
            {"published": STAMP, "floor": 1, "tag": TAG},
            Mock(),
            lambda: {"assets": []} if not self.api.release else self.api.release,
            1,
            2,
            6,
        )

    def instance(self):
        return release.Release(self.args, self.api, self.out, COMMIT, BUILD)

    def tick(self, seconds):
        self.now += seconds

    def shell_run(self, cmd, **kw):
        if cmd[1].endswith("package_macos.sh"):
            t = cmd[4]
            for n in (art.filename(V, t), art.feed(t)):
                (self.out / n).write_bytes(self.api.files[n])
        else:
            self.assertEqual(cmd[1], str(release.MIRROR))
            self.assertEqual(cmd[2:6], ["readyagent", "--publish", "--version", V])
            self.assertIn("--release-plan", cmd)
            self.assertEqual(cmd[-6:], ["--target", "arm64", "--target", "x64", "--target", "windows"])

    def ready(self):
        self.api.release = dict(
            id=42, tag_name=TAG, body="", draft=False, prerelease=False, published_at=STAMP
        )
        self.api.finish()
        return self.api.release

    def plan(self):
        return art.verify_release(self.api.release, V, BUILD, COMMIT, self.api.fetch)

    def test_publish_and_repeat(self):
        self.rel.run()
        self.assertEqual(len(self.api.writes), 7)
        self.assertEqual(self.api.website.call_count, 3)
        self.assertNotIn("body", self.api.writes[-1][2])
        self.assertEqual(self.rel.state[jobs.WIN], 3)
        self.assertEqual(self.shell.call_count, 3)
        self.dispatch.assert_not_called()
        self.args.resume = True
        self.instance().run()
        self.assertEqual(self.shell.call_count, 3)
        self.assertEqual(len(self.api.writes), 7)
        self.api.release["id"] = 43
        with self.assertRaisesRegex(ValueError, "replaced"):
            self.instance().run()

    def test_resume_draft_after_interrupted_upload(self):
        def change(*a, **kw):
            if len(self.api.writes) == 3:
                raise requests.Timeout()
            return real(*a, **kw)

        real = self.api.change
        with patch.object(self.api, "change", side_effect=change), self.assertRaises(requests.Timeout):
            self.rel.run()
        self.args.resume = True
        self.instance().run()
        self.assertEqual(len(self.api.writes), 7)
        self.assertEqual(self.shell.call_count, 3)

    def test_check_no_writes(self):
        self.ready()
        self.args.check = True
        self.rel.run()
        self.assertFalse(list(self.out.iterdir()))
        self.assertEqual(self.api.writes, [])
        self.shell.assert_not_called()
        self.dispatch.assert_not_called()

    def test_delayed_request_and_old_runs(self):
        old = run(20)
        old["created_at"] = "2025-01-01T00:00:00Z"
        self.api.win = [old, run(1), run(2, "release", None), run(3, title="other")]

        def tick(seconds):
            self.tick(seconds)
            if self.now == 3:
                self.api.win = [run(2, "release")]
            if self.now == 4:
                self.api.win.append(run(5))
                self.ready()

        jobs.time.sleep.side_effect = tick
        self.actions.wait_windows()
        self.assertEqual(self.actions.state[jobs.WIN], 5)
        self.dispatch.assert_not_called()

    def test_dispatch_only_once_across_timeout_and_resume(self):
        self.api.win = []
        for _ in range(2):
            with self.assertRaisesRegex(ValueError, "Timed out"):
                self.actions.wait_windows()
        self.dispatch.assert_called_once_with(jobs.WIN, TAG)

    def test_missing_trigger_then_pinned_success(self):
        self.api.win = []

        def start(*args):
            self.ready()
            self.api.win = [run(9), run(10, conclusion="failure")]
            return 9

        self.dispatch.side_effect = start
        self.actions.wait_windows()
        self.dispatch.assert_called_once_with(jobs.WIN, TAG)
        self.assertGreaterEqual(self.now, 2)

    def test_conflict_and_busy(self):
        self.api.win = []
        self.api.busy = True
        with self.assertRaisesRegex(ValueError, "Timed out"):
            self.actions.wait_windows()
        self.ready()["assets"] = [self.api.asset(art.WIN_SUM)]
        with self.assertRaisesRegex(ValueError, "Conflicting"):
            self.actions.wait_windows()
        self.dispatch.assert_not_called()

    def test_skipped_trial_and_failed_jobs(self):
        for j in self.api.jobs:
            for conclusion in ["failure", "skipped", "cancelled"]:
                with patch.dict(j, conclusion=conclusion), self.assertRaisesRegex(ValueError, j["name"]):
                    self.actions.wait_windows()
        self.api.win = [run(3, conclusion="failure")]
        with self.assertRaisesRegex(ValueError, "runs/3"):
            self.actions.wait_windows()
        self.dispatch.assert_not_called()

    def test_missing_checksum_stops_before_oss(self):
        self.args.resume = True
        r = self.ready()
        r["assets"] = [a for a in r["assets"] if a["name"] != art.WIN_SUM]
        with self.assertRaisesRegex(ValueError, "SHA256SUMS-windows-x64"):
            self.rel.run()
        self.dispatch.assert_not_called()
        self.shell.assert_not_called()

    def test_invalid_metadata_or_bytes(self):
        r = self.ready()
        with patch.dict(r, body=""), self.assertRaisesRegex(ValueError, "notes"):
            self.plan()
        for t in art.TARGETS:
            name = art.filename(V, t)
            with patch.dict(self.api.files, {name: b"x"}), self.assertRaisesRegex(ValueError, "digest"):
                self.plan()
            with (
                patch.dict(self.api.keys, {t: Ed25519PrivateKey.generate()}),
                self.assertRaisesRegex(ValueError, "signature"),
            ):
                self.plan()
        with self.assertRaisesRegex(ValueError, "build"):
            art.verify_release(r, V, 1, COMMIT, self.api.fetch)
        with self.assertRaisesRegex(ValueError, "Checksum"):
            art.verify_sums(b"bad", {"foo": "123"})

    def test_r2_lag_then_refresh(self):
        self.ready()
        plan = self.plan()
        old = self.api.channels.pop("windows")
        self.api.channel = lambda host, t: self.api.channels.get(t)

        def refresh(*args):
            self.api.channels["windows"] = old
            self.api.sync = [run(8)]
            return 8

        self.dispatch.side_effect = refresh
        self.actions.wait_r2(plan)
        self.dispatch.assert_called_once_with(jobs.SYNC, TAG)
        with patch.dict(old, size=1), self.assertRaisesRegex(ValueError, "R2 digest"):
            self.actions.matches(plan)
        with patch.dict(old, version="3.0.0"), self.assertRaisesRegex(ValueError, "Newer"):
            self.actions.matches(plan)

    def test_cdn_tamper(self):
        self.ready()
        plan = self.plan()
        for url in self.api.cdn:
            with patch.dict(self.api.cdn, {url: b"bad"}), self.assertRaisesRegex(ValueError, "OSS"):
                art.check_cdn(plan, self.api.fetch, self.api.channel)

    def test_new_release_blocks_even_before_build(self):
        self.ready()["tag_name"] = "v2.3.5"
        with self.assertRaisesRegex(ValueError, "Newer"):
            self.rel.run()
        self.shell.assert_not_called()

    def test_network_retry(self):
        fn = Mock(side_effect=[requests.Timeout(), requests.ConnectionError(), "ok"])
        self.assertEqual(release.retry(fn), "ok")
        self.assertEqual(fn.call_count, 3)

    def test_r2_green_but_stale_times_out_once(self):
        self.ready()
        plan = self.plan()
        self.api.channels["x64"] = dict(version="1.0.0", assetId=1)
        with self.assertRaisesRegex(ValueError, "Timed out"):
            self.actions.wait_r2(plan)
        self.dispatch.assert_called_once_with(jobs.SYNC, TAG)
        self.shell.assert_not_called()

    def test_r2_failed_pinned_run(self):
        self.ready()
        self.actions.state[jobs.SYNC] = 10
        self.api.sync.append(run(10, conclusion="failure"))
        with self.assertRaisesRegex(ValueError, "R2 workflow failed"):
            self.actions.wait_r2(self.plan())

    def test_interrupted_mirror_recovers_without_second_publication(self):
        def fail(cmd, **kw):
            if cmd[1] == str(release.MIRROR):
                raise RuntimeError("Interrupted")
            self.shell_run(cmd, **kw)

        self.shell.side_effect = fail
        with self.assertRaisesRegex(RuntimeError, "Interrupted"):
            self.rel.run()
        self.shell.side_effect = self.shell_run
        self.args.resume = True
        self.instance().run()
        self.assertEqual(self.shell.call_count, 4)
        self.assertEqual(len(self.api.writes), 7)
        self.dispatch.assert_not_called()

    def test_windows_features_must_be_preserved(self):
        with patch.object(release, "features", return_value="- Confirmed change"):
            with self.assertRaisesRegex(ValueError, "confirmed release bullets"):
                self.rel.run()
        self.assertEqual(self.shell.call_count, 2)

    def test_new_release_arrives_during_wait(self):
        self.api.win = [run(2, "release", None)]

        def race(seconds):
            self.tick(seconds)
            self.api.release["tag_name"] = "v2.3.5"

        jobs.time.sleep.side_effect = race
        with self.assertRaisesRegex(ValueError, "Newer"):
            self.rel.run()
        self.dispatch.assert_not_called()
        self.assertEqual(self.shell.call_count, 2)


class Notes(unittest.TestCase):
    def test_no_cross_platform_or_cross_version_fallback(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(release, "ROOT", Path(directory)):
            path = Path(directory) / "CHANGELOG.md"
            path.write_text(
                "## ReadyAgent 2.3.4\n### macOS 更新\n- Mac only\n"
                "## ReadyAgent 2.3.3\n### Windows 更新\n- Older build\n"
            )
            with self.assertRaisesRegex(ValueError, "Windows"):
                release.features(V, "Windows")
            path.write_text(path.read_text().replace("### macOS", "### Windows 更新\n- Win\n### macOS"))
            self.assertEqual(release.features(V, "Windows"), "- Win")
            self.assertEqual(release.features(V, "macOS"), "- Mac only")


if __name__ == "__main__":
    unittest.main()
