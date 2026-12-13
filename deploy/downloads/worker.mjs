// Release sync writes versioned installers once; a replacement gets a new digest path.
const installer = /^v(\d{1,8}\.\d{1,8}\.\d{1,8})\/(?:[a-f0-9]{64}\/)?ReadyAgent_\1_(?:macos_(?:arm64|x64)\.dmg|windows_x64\.exe)$/;
const channel = /^channels\/stable\/(?:arm64|x64|windows)\.json$/;

const creatorInstaller = /^creator-distill\/desktop\/v(\d{1,8}\.\d{1,8}\.\d{1,8})\/[a-f0-9]{64}\/CreatorDistill_\1_(?:macos_(?:arm64|x64)\.dmg|windows_x64\.exe)$/;
const creatorChannel = /^creator-distill\/desktop\/channels\/stable\/(?:arm64|x64|windows)\.json$/;

const codexCLI = "tools/windows/x64/05f473573f38b3f4dc9484e6807a511a1bb0e128dfa50816dafc5f79e553cdca/";
const publicToolFiles = new Set([
  codexCLI + "codex-0.153.4-win32-x64.tgz",
  codexCLI + "LICENSE",
  codexCLI + "NOTICE",
  "tools/windows/x64/e0c287fb14ba150802b63814d632e6cd5288b362dddbd5b85c9d4317ebe22bff/Codex-26.1201.5006-x64.msix",
  "tools/windows/x64/dfc789cb60a88a5ba794c25903ebfc0f4552c650a157933b056c984366dbedca/Claude-1.49585.0-x64.msix",
]);

function rangeFor(request, etag) {
  const validator = request.headers.get("If-Range");
  if (validator && validator !== etag) return null;
  const match = /^bytes=(\d*)-(\d*)$/i.exec(request.headers.get("Range") ?? "");
  if (!match || (!match[1] && !match[2])) return null;
  const start = Number(match[1]);
  const end = Number(match[2]);
  if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end)) return null;
  if (!match[1]) return end ? { suffix: end } : null;
  if (!match[2]) return { offset: start };
  if (end < start || !Number.isSafeInteger(end - start + 1)) return null;
  return { offset: start, length: end - start + 1 };
}

export default {
  async fetch(request, env) {
    if (!["GET", "HEAD"].includes(request.method)) {
      return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
    }
    const key = new URL(request.url).pathname.slice(1);
    const isFile = installer.test(key) || creatorInstaller.test(key) || publicToolFiles.has(key);
    if (!isFile && !channel.test(key) && !creatorChannel.test(key)) return new Response(null, { status: 404 });

    const head = request.method === "HEAD";
    const etag = `"${key}"`;
    const range = isFile && !head ? rangeFor(request, etag) : null;
    let object;
    try {
      object = head ? await env.INSTALLERS.head(key) : await env.INSTALLERS.get(key, range ? { range } : {});
    } catch (err) {
      if (range && String(err).includes("(10039)")) return new Response(null, { status: 416 });
      throw err;
    }
    if (!object) return new Response(null, { status: 404 });

    const headers = new Headers();
    object.writeHttpMetadata(headers);
    headers.set("ETag", isFile ? etag : object.httpEtag);
    headers.set("Content-Length", String(object.size));
    if (publicToolFiles.has(key) && key.endsWith(".tgz")) {
      headers.set("Link", `</${codexCLI}LICENSE>; rel="license", </${codexCLI}NOTICE>; rel="related"`);
    }
    if (isFile) headers.set("Accept-Ranges", "bytes");
    if (range && object.range) {
      const offset = range.suffix !== undefined ? Math.max(0, object.size - range.suffix) : range.offset;
      const length = Math.min(range.length ?? object.size, object.size - offset);
      if (length <= 0) return new Response(null, { status: 416, headers: { "Content-Range": `bytes */${object.size}` } });
      headers.set("Content-Range", `bytes ${offset}-${offset + length - 1}/${object.size}`);
      headers.set("Content-Length", String(length));
      return new Response(object.body, { status: 206, headers });
    }
    return new Response(head ? null : object.body, { headers });
  },
};
