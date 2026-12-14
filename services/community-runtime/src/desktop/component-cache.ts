import { randomUUID } from 'node:crypto';
import { lstatSync, mkdirSync, readFileSync, realpathSync } from 'node:fs';
import { lstat, readdir, rename, rm, rmdir, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { setTimeout as sleep } from 'node:timers/promises';

const day = 86_400_000;
const base = process.platform === 'win32' ? process.env.LOCALAPPDATA || join(homedir(), 'AppData', 'Local') : join(homedir(), 'Library', 'Caches');
export const cacheRoot = join(base, 'ReadyAgent', 'skill-components', process.platform + '-' + process.arch);
export const componentStaging = join(cacheRoot, '.staging');

function directory(path: string) {
  return lstatSync(path, {throwIfNoEntry: false})?.isDirectory() === true;
}

// Never follow a replacement symlink/junction into an employee's workspace.
function initialize() {
  mkdirSync(base, {recursive: true});
  let current = base;
  for (const part of ['ReadyAgent', 'skill-components', process.platform + '-' + process.arch, '.staging']) {
    current = join(current, part);
    if (!directory(current)) mkdirSync(current, {recursive:true, mode: 0o700});
    if (!directory(current)) throw Error('Unsafe cache directory');
  }
  if (resolve(realpathSync(base), 'ReadyAgent', 'skill-components', process.platform + '-' + process.arch, '.staging') !== realpathSync(componentStaging))
    throw Error('Unexpected cache location');
}

// A shared SQLite read transaction covers the entire turn, including the gaps
// between tool calls. The OS releases it even after a crash. Cleanup needs an
// exclusive transaction; no PID files or expiring leases.
function lock(exclusive: boolean) {
  initialize();
  const path = join(componentStaging, 'usage.sqlite');
  const info = lstatSync(path, {throwIfNoEntry: false});
  if (info && !info.isFile()) throw Error('Invalid cache lock');
  const db = new DatabaseSync(path);
  try {
    db.exec(exclusive ? 'BEGIN EXCLUSIVE' : 'BEGIN; SELECT count(*) FROM sqlite_schema');
    return db;
  } catch (err) {
    db.close();
    if ((err as {errcode?: number}).errcode !== 5) throw err;
    return undefined;
  }
}

export async function useCache(signal?: AbortSignal) {
  for (;;) {
    signal?.throwIfAborted();
    const db = lock(false);
    if (db) return db;
    await sleep(100, undefined, {signal});
  }
}

async function bytes(path: string): Promise<number> {
  const stat = await lstat(path);
  if (!stat.isDirectory()) return stat.isFile() ? stat.size : 0;
  let size = 0;
  for (const entry of await readdir(path, {withFileTypes: true})) {
    if (entry.isSymbolicLink()) continue;
    size += await bytes(join(path, entry.name));
  }
  return size;
}

function complete(dir: string, key: string) {
  const marker = join(dir, '.complete');
  const stat = lstatSync(marker, {throwIfNoEntry: false});
  if (stat?.isFile() && stat.size === key.length && readFileSync(marker, 'utf8') === key) return stat;
  return undefined;
}

export async function manageCache(action: 'size' | 'clear' | 'sweep', versions: Record<string, string>, now = Date.now()) {
  initialize();
  const last = join(componentStaging, 'last-sweep');
  const today = new Date(now).toDateString();
  const checked = () => lstatSync(last, {throwIfNoEntry:false})?.isFile() && readFileSync(last, 'utf8') === today;
  const result = {bytes: 0, removed: 0, busy: false, failed: 0};
  if (action === 'sweep' && checked()) return result;
  const db = action === 'size' ? undefined : lock(true);
  if (action !== 'size' && !db) return {...result, busy: true};
  const retired: string[] = [];
  async function visit(path: string, expired: boolean) {
    try {
      if (action === 'size') {
        result.bytes += await bytes(path);
      } else if (action === 'clear' || expired) {
        const trash = join(componentStaging, 'trash-' + randomUUID());
        await rename(path, trash);
        retired.push(trash);
      }
    } catch { result.failed++; }
  }
  try {
    if (action === 'sweep' && checked()) return result;
    const keys = (await readdir(cacheRoot)).filter(k => /^[0-9a-f]{16}$/.test(k) && directory(join(cacheRoot,k)));
    for (const [name, current] of Object.entries(versions)) {
      const currentDir = join(cacheRoot,current,name);
      const installed = keys.includes(current) && directory(currentDir) && complete(currentDir, current);
      for (const key of keys) {
        const dir = join(cacheRoot, key, name);
        if (!directory(dir)) continue;
        const marker = complete(dir, key);
        if (!marker) continue; // Unknown content is never a cleanup target.
        // Updating last-use mtime does not reset the replacement's installation date.
        // On HFS+ two distinct installations can share a birth second.
        const replaced = installed && key !== current && installed.birthtimeMs >= marker.birthtimeMs &&
          now - Math.max(installed.birthtimeMs, marker.mtimeMs) >= 7 * day;
        await visit(dir, !!replaced || now - marker.mtimeMs >= 90 * day);
      }
      const staging = join(componentStaging,name);
      if (directory(staging)) {
        for (const entry of await readdir(staging)) {
          const folder = join(staging, entry);
          if (/^install-[a-zA-Z0-9]{6}$/.test(entry) && directory(folder))
            await visit(folder, now - (await lstat(folder)).mtimeMs >= day);
        }
      }
    }
    if (action !== 'size') {
      for (const key of keys) {
        // Remove only empty version directories. Never recurse into unrecognized contents.
        await rmdir(join(cacheRoot,key)).catch(() => {});
      }
    }
    for (const name of await readdir(componentStaging)) {
      const path = join(componentStaging, name);
      if (/^trash-[0-9a-f-]{36}$/.test(name) && directory(path) && !retired.includes(path)) {
        if (action === 'size') result.bytes += await bytes(path);
        else retired.push(path);
      }
    }
    if (action === 'sweep' && !result.failed) {
      const temp = join(componentStaging, randomUUID());
      await writeFile(temp, today, {flag:'wx'});
      await rename(temp, last);
    }
  } finally { db?.close(); }
  // Only detached trees are purged. No file deletion while holding the turn lock.
  for (const trash of retired) {
    try { await rm(trash, {recursive: true, force: true, maxRetries: 3}); result.removed++; }
    catch { result.failed++; }
  }
  return result;
}
