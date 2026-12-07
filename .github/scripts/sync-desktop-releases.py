"""Publish the newest stable GitHub asset independently for each supported installer."""
import json
import os
import re
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

RELEASES = "https://api.github.com/repos/lightarrives/ReadyAgent/releases"
SYNC = "https://readyagent-release-sync.lqkb123.workers.dev/sync"
SUFFIX = {"arm64": "macos_arm64.dmg", "x64": "macos_x64.dmg", "windows": "windows_x64.exe"}


def select_installers(releases):
    found = {}
    for release in releases:
        tag = release["tag_name"]
        if release["draft"] or release["prerelease"] or not re.fullmatch(r"v(?:0|[1-9]\d{0,7})(?:\.(?:0|[1-9]\d{0,7})){2}", tag):
            continue
        version = tag[1:]
        for asset in release["assets"]:
            if asset["state"] != "uploaded":
                continue
            for target, suffix in SUFFIX.items():
                if asset["name"] != f"ReadyAgent_{version}_{suffix}":
                    continue
                rank = tuple(map(int, version.split("."))) + (asset["id"],)
                if target not in found or rank > found[target][0]:
                    found[target] = (rank, dict(target=target, version=version, size=asset["size"],
                                                assetId=asset["id"], sha256=(asset.get("digest") or "").removeprefix("sha256:")))
    return [item for _, item in found.values()]


def releases():
    url = RELEASES + "?per_page=100"
    while url:
        req = Request(url, headers={"Authorization": "Bearer " + os.environ["GH_TOKEN"], "User-Agent": "ReadyAgent releases"})
        with urlopen(req, timeout=30) as response:
            yield from json.load(response)
            link = re.search(r'<([^>]+)>; rel="next"', response.headers.get("Link", ""))
            url = link.group(1) if link else None


def main():
    failed = False
    for asset in select_installers(releases()):
        req = Request(SYNC, data=json.dumps(asset).encode(), headers={
            "Content-Type": "application/json", "Authorization": "Bearer " + os.environ["RELEASE_SYNC_TOKEN"],
            "User-Agent": "ReadyAgent-Release-Sync/1.0 (+https://github.com/lightarrives/ReadyAgent)",
        })
        for attempt in range(3):
            try:
                with urlopen(req, timeout=600) as response:
                    print(asset["target"], asset["version"], response.read().decode(), flush=True)
                break
            except (HTTPError, URLError, TimeoutError) as err:
                detail = err.read(400).decode(errors="replace") if isinstance(err, HTTPError) else str(err)
                print(f'{asset["target"]}: {err} {detail}', file=sys.stderr, flush=True)
                if attempt == 2:
                    failed = True
                else:
                    time.sleep(5 * (attempt + 1))
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
