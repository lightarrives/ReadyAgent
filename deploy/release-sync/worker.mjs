const suffixes = new Map([
  ["arm64", "macos_arm64.dmg"],
  ["x64", "macos_x64.dmg"],
  ["windows", "windows_x64.exe"],
]);
const versions = /^(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})$/;
const github = "https://github.com/lightarrives/ReadyAgent/releases/download/";
const publicOrigin = "https://downloads.lightarrives.com/";

function compareVersion(a, b) {
  const right = b.split(".").map(Number);
  return a.split(".").map((part, i) => Number(part) - right[i]).find(diff => diff !== 0) ?? 0;
}

function matches(object, size, sha256) {
  const checksum = object?.checksums?.toJSON().sha256;
  return object?.size === size && checksum === sha256;
}

export async function sync(bucket, asset, get = fetch) {
  const { target, version, size, sha256, assetId } = asset;
  if (!suffixes.has(target) || typeof version !== "string" || !versions.test(version) ||
      typeof sha256 !== "string" || !/^[0-9a-f]{64}$/.test(sha256) ||
      !Number.isSafeInteger(size) || size < 1 || !Number.isSafeInteger(assetId) || assetId < 1) {
    throw new TypeError("Invalid release asset");
  }
  const channel = `channels/stable/${target}.json`;
  const previous = await bucket.get(channel);
  if (previous) {
    const current = await previous.json();
    const order = compareVersion(version, current.version);
    if (order < 0 || (order === 0 && current.assetId > assetId)) return "older release skipped";
    if (order === 0 && current.sha256 === sha256 && current.assetId === assetId &&
        matches(await bucket.head(current.path), size, sha256)) return "already synced";
  }

  const filename = `ReadyAgent_${version}_${suffixes.get(target)}`;
  const releasePath = `v${version}/${filename}`;
  // Reuse verified objects from before automatic mirroring was introduced.
  let path = releasePath;
  if (!matches(await bucket.head(path), size, sha256)) {
    path = `v${version}/${sha256}/${filename}`;
    if (!matches(await bucket.head(path), size, sha256)) {
      const source = await get(github + releasePath, { headers: { "User-Agent": "ReadyAgent release sync" } });
      if (source.status !== 200 || Number(source.headers.get("Content-Length")) !== size) {
        throw new Error(`GitHub returned unexpected size or status for ${filename}`);
      }
      await bucket.put(path, source.body, {
        sha256,
        httpMetadata: {
          contentType: "application/octet-stream",
          contentDisposition: `attachment; filename="${filename}"`,
          cacheControl: "public, max-age=31536000, immutable",
        },
      });
    }
  }

  const live = await get(publicOrigin + path + "?download=1", { method: "HEAD" });
  if (live.status !== 200 || Number(live.headers.get("Content-Length")) !== size ||
      !live.headers.get("Content-Disposition")?.includes(filename)) {
    throw new Error(`Public installer is not ready: ${filename}`);
  }
  const updated = await bucket.put(channel, JSON.stringify({ version, path, sha256, size, assetId }), {
    onlyIf: previous ? { etagMatches: previous.etag } : { etagDoesNotMatch: "*" },
    httpMetadata: { contentType: "application/json", cacheControl: "no-store" },
  });
  if (!updated) throw new Error("Concurrent publish; retry");
  return "published";
}

export default {
  async fetch(request, env) {
    if (request.method !== "POST" || new URL(request.url).pathname !== "/sync") return new Response(null, { status: 404 });
    if (!env.RELEASE_SYNC_TOKEN || request.headers.get("Authorization") !== `Bearer ${env.RELEASE_SYNC_TOKEN}`) {
      return new Response(null, { status: 403 });
    }
    try {
      return new Response(await sync(env.INSTALLERS, await request.json()));
    } catch (error) {
      console.error(error.message);
      return new Response(error.message, { status: 500 });
    }
  },
};
