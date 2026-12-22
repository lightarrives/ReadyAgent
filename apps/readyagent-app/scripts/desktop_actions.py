"""Coordinate asynchronous release jobs. Persist intent before non-idempotent dispatches."""

import re
import subprocess
import time

from desktop_artifacts import REPO, WEB, R2, WIN_SUM, filename, feed, index, number, require

WIN = "windows-installer.yml"
SYNC = "sync-desktop-releases.yml"
ACTIONS = WEB + "/actions"


def dispatch(workflow, tag):
    cmd = ["gh", "workflow", "run", workflow, "--repo", REPO, "--ref", "main"]
    if workflow == WIN:
        cmd += ["-f", "tag=" + tag, "-f", "publish=true"]
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    require(
        result.returncode == 0, f"Dispatch uncertain. Check {ACTIONS}/workflows/{workflow} before resuming"
    )
    match = re.search(r"/actions/runs/(\d+)", result.stdout)
    return int(match[1]) if match else None


def active(run):
    return run["status"] != "completed"


def link(run):
    return f"{ACTIONS}/runs/{run['id']}"


class Actions:
    def __init__(self, api, state, save, guard, interval=20, grace=180, timeout=5400):
        self.api, self.state, self.save, self.guard = api, state, save, guard
        self.interval, self.grace, self.timeout = interval, grace, timeout
        self.tag = state["tag"]
        self.version = self.tag[1:]

    def runs(self, workflow):
        runs = self.api.pages(
            f"actions/workflows/{workflow}/runs", "workflow_runs", {"created": ">=" + self.state["published"]}
        )
        return sorted(
            (
                r
                for r in runs
                if r["created_at"] >= self.state["published"] and r["id"] > self.state.get("floor", 0)
            ),
            key=lambda r: r["id"],
            reverse=True,
        )

    def start(self, name):
        key = name + "_requested"
        if self.state.get(key):
            return
        self.state[key] = True
        self.save()
        run_id = dispatch(name, self.tag)
        if run_id:
            self.state[name] = run_id
            self.save()

    def pause(self, deadline, url):
        remaining = deadline - time.monotonic()
        require(remaining > 0, f"Timed out waiting for {url}. Inspect Actions and --resume")
        time.sleep(min(self.interval, remaining))

    def wait_windows(self):
        start = time.monotonic()
        deadline = start + self.timeout
        url = f"{ACTIONS}/workflows/{WIN}"
        title = "Windows x64 • " + self.tag
        expected = {filename(self.version, "windows"), WIN_SUM, feed("windows")}
        while True:
            release = self.guard()
            present = expected.intersection(index(release))
            runs = [r for r in self.runs(WIN) if r["display_title"] == title]
            requests = [r for r in runs if r["event"] == "release"]
            if requests and not self.state.get("request_seen"):
                self.state["request_seen"] = requests[0]["id"]
                self.save()
                print("Release request", link(requests[0]), flush=True)
            if any(map(active, requests)):
                start = time.monotonic()
            builds = [r for r in runs if r["event"] == "workflow_dispatch" and r["head_branch"] == "main"]
            pinned = self.state.get(WIN)
            if pinned:
                builds = [r for r in builds if r["id"] == pinned]
                url = f"{ACTIONS}/runs/{pinned}"
            if builds:
                run = builds[0]
                url = link(run)
                if not pinned:
                    self.state[WIN] = run["id"]
                    self.save()
                    print("Windows", url, flush=True)
                if not active(run):
                    require(run["conclusion"] == "success", f"Windows {run['conclusion']}: {url}")
                    # A retry of failed jobs may reuse the successful installer of a prior attempt.
                    jobs = self.api.pages(f"actions/runs/{run['id']}/jobs", "jobs", {"filter": "all"})
                    by_name = {j["name"]: j for j in sorted(jobs, key=lambda j: j["id"])}
                    for job in ("installer", "publish"):
                        require(
                            by_name.get(job, {}).get("conclusion") == "success",
                            f"Windows {job} failed, skipped or missing: {url}",
                        )
                    final = self.guard()
                    missing = expected.difference(index(final))
                    require(not missing, f"Missing GitHub assets {sorted(missing)}: {url}")
                    return final
            elif not pinned and time.monotonic() - start >= self.grace:
                require(not present, f"Conflicting Windows assets {sorted(present)}. Inspect {url}")
                if requests and requests[0]["conclusion"] != "success":
                    raise ValueError("Release request failed: " + link(requests[0]))
                # Check older queued executions too. A run may have started before publication.
                if not self.state.get(WIN + "_requested") and not self.api.pending(WIN, title):
                    require(not expected.intersection(index(self.guard())), f"Windows assets appeared: {url}")
                    if not any(
                        r["display_title"] == title and (active(r) or r["event"] == "workflow_dispatch")
                        for r in self.runs(WIN)
                    ):
                        self.start(WIN)
            self.pause(deadline, url)

    def matches(self, plan):
        ok = True
        for t, info in plan["targets"].items():
            current = self.api.channel(R2, t)
            want = info["channel"]
            if current:
                require(number(current["version"]) <= number(self.version), f"Newer R2 version: {t}")
                if current["version"] == self.version:
                    require(current["assetId"] <= want["assetId"], f"Newer R2 asset: {t}")
                    if current["assetId"] == want["assetId"]:
                        require(current == want, f"R2 digest, size or path mismatch: {t}")
            ok &= current == want
        return ok

    def wait_r2(self, plan):
        start = time.monotonic()
        deadline = start + self.timeout
        url = f"{ACTIONS}/workflows/{SYNC}"
        while True:
            self.guard()
            runs = self.runs(SYNC)
            ready = self.matches(plan)
            pinned = self.state.get(SYNC)
            if pinned:
                runs = [run for run in runs if run["id"] == pinned]
                url = f"{ACTIONS}/runs/{pinned}"
            if runs:
                url = link(runs[0])
                if ready and any(r["conclusion"] == "success" for r in runs):
                    print(
                        "R2 verified", link(next(r for r in runs if r["conclusion"] == "success")), flush=True
                    )
                    return
                if pinned and not active(runs[0]):
                    require(runs[0]["conclusion"] == "success", f"R2 workflow failed: {url}")
            if (
                not ready
                and not pinned
                and not self.state.get(SYNC + "_requested")
                and not any(map(active, runs))
                and time.monotonic() - start >= self.grace
                and not self.api.pending(SYNC)
            ):
                self.guard()
                if not self.matches(plan):
                    self.start(SYNC)
            self.pause(deadline, url)
