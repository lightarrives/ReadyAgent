import { test } from "node:test";
import assert from "node:assert/strict";
import syncWorker from "./worker.mjs";
import downloads from "../downloads/worker.mjs";

const prefix = "creator-distill/desktop/";
const sha256 = "a".repeat(64);
const arm = { version: "1.0.0", size: 64, assetId: 1, sha256, target: "arm64" };
const env = { RELEASE_SYNC_TOKEN: "test-ready", CREATOR_RELEASE_SYNC_TOKEN: "test-creator" };
const request = (path, token, asset = arm) => new Request("https://example.org/sync" + path, {
  method: "POST", headers: { Authorization: "Bearer " + token }, body: JSON.stringify(asset),
});

test("each token is restricted to one release route", async () => {
  for (const [path, token] of [["", "test-creator"], ["/creator-distill", "test-ready"]]) {
    assert.equal((await syncWorker.fetch(request(path, token), env)).status, 403);
  }
  assert.equal((await syncWorker.fetch(request("/creator-distill", "undefined"), {})).status, 403);
});

test("independent stable manifests, supplemental Windows release, resume and rollback", async t => {
  const data = new Map();
  const bucket = {
    async head(key) { return data.get(key); },
    async get(key, options) {
      const obj = data.get(key);
      return options?.range && obj ? { ...obj, range: options.range, body: obj.body.slice(options.range.offset) } : obj;
    },
    async put(key, body, options) {
      const item = {
        size: body.length, body, json: async () => JSON.parse(body),
        checksums: { toJSON: () => ({ sha256: options.sha256 }) },
        writeHttpMetadata(headers) { headers.set("Content-Disposition", options.httpMetadata.contentDisposition); },
      };
      data.set(key, item);
      return item;
    },
  };
  const bindings = { ...env, INSTALLERS: bucket };
  const download = (key, init) => downloads.fetch(new Request("https://downloads.lightarrives.com/" + key, init), bindings);
  t.mock.method(globalThis, "fetch", async (url, init) => {
    if (url.startsWith("https://github.com/")) {
      const repo = url.includes("CreatorDistill_") ? "creator-distill" : "ReadyAgent";
      assert.ok(url.startsWith("https://github.com/lightarrives/" + repo + "/releases/download/"));
      return { status: 200, headers: new Headers({ "Content-Length": "64" }), body: "a".repeat(64) };
    }
    return downloads.fetch(new Request(url, init), bindings);
  });
  const post = async (asset, creator = true) => {
    const req = creator ? request("/creator-distill", "test-creator", asset) : request("", "test-ready", asset);
    const res = await syncWorker.fetch(req, bindings);
    assert.equal(res.status, 200);
    return res.text();
  };
  const channel = "channels/stable/arm64.json";
  assert.equal(await post(arm, false), "published");
  assert.equal(await post({ ...arm, prefix: "", repo: "ReadyAgent" }), "published");
  assert.equal(await post(arm), "already synced");
  assert.equal(await post({ ...arm, version: "0.9.9" }), "older release skipped");
  assert.equal((await download(prefix + "channels/stable/windows.json")).status, 404);
  assert.equal(await post({ ...arm, target: "windows", version: "1.0.1", assetId: 2 }), "published");
  assert.equal((await download("channels/stable/windows.json")).status, 404);
  const key = (await (await download(prefix + channel)).json()).path;
  assert.equal(key, "v1.0.0/" + sha256 + "/CreatorDistill_1.0.0_macos_arm64.dmg");
  assert.equal((await download(key)).status, 404);
  const readyKey = (await (await download(channel)).json()).path;
  assert.match(readyKey, /ReadyAgent_/);
  assert.equal((await download(prefix + readyKey)).status, 404);
  const resumed = await download(prefix + key, { headers: { Range: "bytes=16-" } });
  assert.equal(resumed.status, 206);
  assert.equal(resumed.headers.get("Content-Range"), "bytes 16-63/64");
  assert.equal((await resumed.text()).length, 48);
});
