import { createHash } from 'node:crypto';
import { execFile } from 'node:child_process';
import { existsSync, lstatSync, readFileSync, statSync, utimesSync } from 'node:fs';
import { copyFile, mkdir, mkdtemp, rename, rm, writeFile } from 'node:fs/promises';
import { DatabaseSync } from 'node:sqlite';
import { setTimeout as sleep } from 'node:timers/promises';
import { componentStaging, cacheRoot, manageCache, useCache } from './component-cache.js';
import { digest, installVideo, videoComponents, videoEntry, videoVersion } from './video-components.js';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { LocalError } from './ledger.js';

export const components = ['python', 'browser', ...videoComponents] as const;
type Component = typeof components[number];
type Archive = { url: string; hash: string; entry: string };
const assets = fileURLToPath(new URL('../../assets/optional/', import.meta.url));
const requirements = join(assets, 'python-requirements.lock');
const specs: Record<string, Record<Component, Archive>> = JSON.parse(readFileSync(join(assets, 'components.json'), 'utf8'));
const platform = process.platform + '-' + process.arch;
const windows = process.platform === 'win32';
const componentVersion = (name: Component) => {
  if (name !== 'python' && name !== 'browser') return videoVersion(name);
  const hash = createHash('sha256').update(JSON.stringify(specs[platform]?.[name] ?? {}));
  if (name === 'python') hash.update(readFileSync(requirements));
  return hash.digest('hex').slice(0, 16);
};
export const versions = Object.fromEntries(components.map(name => [name,componentVersion(name)])) as Record<Component,string>;
export const cacheCommand = (action: 'size' | 'clear' | 'sweep') => manageCache(action, versions);
const exec = promisify(execFile);

export function optionalDirectory(name: Component): string {
  return join(cacheRoot, versions[name], name);
}

// Basic captions and template rendering share the pinned FFmpeg installation.
export async function videoEncoder(signal: AbortSignal): Promise<string> {
  const root = await ensureComponent('ffmpeg', signal);
  const binary = join(root, videoEntry('ffmpeg'));
  const manifest = JSON.parse(readFileSync(join(assets, 'video', 'ffmpeg.json'), 'utf8'));
  signal.throwIfAborted();
  if (await digest(binary) !== manifest['ffmpeg-' + platform]?.binary) {
    throw new LocalError('local.component_unavailable');
  }
  return binary;
}

function entry(name: Component) {
  return name === 'python' || name === 'browser' ? specs[platform]?.[name]?.entry : videoEntry(name);
}

// Detect truncated or replaced payloads without rehashing a large model on every call.
function footprint(folder: string, name: Component) {
  const files = [entry(name)!];
  if (name === 'ffmpeg') files.push(windows ? 'ffprobe.exe' : 'ffprobe');
  if (name === 'hyperframes') files.push('node_modules/gsap/dist/gsap.min.js', 'package-lock.json');
  if (name === 'whisper') files.push('config.json', 'tokenizer.json', 'vocabulary.txt');
  return JSON.stringify(files.map(file => {
    const stat = statSync(join(folder, file));
    if (!stat.isFile() || !stat.size) throw Error('Incomplete cache');
    return [stat.size, Math.trunc(stat.mtimeMs)];
  }));
}

function ready(name: Component) {
  const folder = optionalDirectory(name);
  const marker = join(folder,'.complete');
  const main = entry(name);
  if (!main || !lstatSync(dirname(folder),{throwIfNoEntry:false})?.isDirectory() ||
      !lstatSync(folder,{throwIfNoEntry:false})?.isDirectory() ||
      !lstatSync(marker,{throwIfNoEntry:false})?.isFile() || readFileSync(marker,'utf8') !== versions[name] ||
      !existsSync(join(folder,main))) return false;
  if (name === 'browser' && !existsSync(join(folder,'chromium_headless_shell-1243','INSTALLATION_COMPLETE'))) return false;
  if (name === 'hyperframes' && !existsSync(join(folder,'node_modules/gsap/dist/gsap.min.js'))) return false;
  if (name === 'ffmpeg' && !existsSync(join(folder,windows?'ffprobe.exe':'ffprobe'))) return false;
  try {
    const fingerprint = join(folder, '.footprint');
    if (existsSync(fingerprint) && readFileSync(fingerprint,'utf8') !== footprint(folder,name)) return false;
  } catch { return false; }
  const now = new Date();
  utimesSync(marker, now, now);
  return true;
}

export function shellComponents(command: string, requested: readonly string[], pythonScope: boolean): Component[] {
  const components: Component[] = [];
  if (pythonScope || requested.includes('python') || /\b(?:python(?:3(?:\.12)?)?|pip3?|py)(?:\.exe)?\b|\.py\b/i.test(command)) components.push('python');
  if (requested.includes('browser') || /\b(?:playwright|chromium|chrome-headless-shell)\b/i.test(command)) components.push('browser');
  if (requested.includes('asr') && !components.includes('python')) components.push('python');
  for (const name of videoComponents) if (requested.includes(name) || (name === 'whisper' && requested.includes('asr'))) components.push(name);
  return components;
}

// Each employee owns a separate host process. An OS-backed transaction releases
// the install lock even if the app closes halfway through a download.
export async function ensureComponent(name: Component, signal: AbortSignal): Promise<string> {
  signal.throwIfAborted();
  const lease = await useCache(signal);
  try { return await ensureLocked(name, signal); } finally { lease.close(); }
}

async function ensureLocked(name: Component, signal: AbortSignal): Promise<string> {
  if (!components.includes(name) || !specs[platform]) throw new LocalError('local.component_unavailable');
  if (ready(name)) return optionalDirectory(name);
  const lock = new DatabaseSync(join(componentStaging, name + '.sqlite'));
  try {
    for (;;) {
      signal.throwIfAborted();
      try { lock.exec('BEGIN IMMEDIATE'); break; }
      catch (error) {
        if ((error as {errcode?: number}).errcode !== 5) throw error;
        await sleep(250, undefined, {signal});
      }
    }
    if (ready(name)) return optionalDirectory(name);
    return await install(name, signal);
  } finally {
    lock.close();
  }
}

// Keep the upstream manifest as the cache identity and checksum authority.
// Only resolve the download route on a cache miss, never fall back abroad.
function domesticArchive(url: string): string {
  const routes = [
    ['https://github.com/astral-sh/python-build-standalone/releases/download/', 'python-build-standalone/'],
    ['https://cdn.playwright.dev/builds/cft/', 'chrome-for-testing/'],
  ] as const;
  for (const [origin, folder] of routes) {
    if (url.startsWith(origin)) return 'https://registry.npmmirror.com/-/binary/' + folder + url.slice(origin.length);
  }
  throw new LocalError('local.component_unavailable');
}

async function install(name: Component, signal: AbortSignal): Promise<string> {
  const destination = optionalDirectory(name);
  // The component lock makes it safe to discard an incomplete previous attempt.
  const work = join(componentStaging, name);
  await mkdir(work, {recursive:true, mode: 0o700});
  if (!lstatSync(work).isDirectory()) throw new LocalError('local.component_unavailable');
  const stage = await mkdtemp(join(work, 'install-'));
  const output = join(stage, 'payload');
  const file = join(stage, 'download');
  const system = join(process.env.SystemRoot || 'C:\\Windows', 'System32');
  // Keep account credentials and user tool configuration out of installers.
  const env: NodeJS.ProcessEnv = { HOME: stage, USERPROFILE: stage, TMPDIR: stage, TEMP: stage, TMP: stage,
    PATH: windows ? system : '/usr/bin:/bin', ...(windows ? { SystemRoot: dirname(system), WINDIR: dirname(system) } : {}) };
  for (const key of ['HTTPS_PROXY', 'HTTP_PROXY', 'NO_PROXY', 'https_proxy', 'http_proxy', 'no_proxy', 'SSL_CERT_FILE']) {
    if (process.env[key]) env[key] = process.env[key];
  }
  const options = { cwd: stage, env, signal, windowsHide: true, timeout: 300000, maxBuffer: 1024 * 1024 };
  try {
    await mkdir(output);
    async function download(url: string, file: string, hash: string) {
      await exec(windows ? join(system, 'curl.exe') : '/usr/bin/curl',
        ['-q', '--fail', '--silent', '--show-error', '--location', '--proto', '=https', '--proto-redir', '=https',
          '--retry', '2', '--connect-timeout', '20', '--max-time', '240', '-o', file, url], options);
      if (await digest(file) !== hash) throw Error('integrity');
    }
    if (name !== 'python' && name !== 'browser') {
      const python = join(optionalDirectory('python'), specs[platform]!.python.entry);
      await installVideo(name, output, python, async (cmd, args, cwd = stage) => {
        await exec(cmd, args, {...options, cwd});
      }, download);
      if (!existsSync(join(output, videoEntry(name)))) throw Error('layout');
    } else {
      const archive = specs[platform]![name];
      await download(domesticArchive(archive.url), file, archive.hash);
      const target = name === 'browser' ? join(output, 'chromium_headless_shell-1243') : output;
      await mkdir(target, { recursive: true });
      await exec(windows ? join(system, 'tar.exe') : '/usr/bin/tar', ['-xf', file, '-C', target], options);
      if (!existsSync(join(output, archive.entry))) throw Error('archive layout');
      if (name === 'python') {
        const python = join(output, archive.entry);
        // pip writes absolute interpreter paths in console scripts (including
        // Windows .exe launchers). Generate these for the final cache location.
        const installWheels = [
          'import sys',
          'from pip._internal.cli.main import main',
          'from pip._internal.operations.install.wheel import PipScriptMaker',
          'from pip._vendor.distlib.scripts import enquote_executable',
          'PipScriptMaker.executable = enquote_executable(sys.argv[1])',
          'sys.exit(main(sys.argv[2:]))',
        ].join('\n');
        await exec(python, ['-I', '-c', installWheels, join(destination, archive.entry), '--isolated', '--disable-pip-version-check', 'install',
          '--index-url', 'https://mirrors.huaweicloud.com/repository/pypi/simple', '--break-system-packages', '--only-binary=:all:', '--no-deps',
          '--no-cache-dir', '--no-warn-script-location', '--require-hashes', '-r', requirements], options);
        await exec(python, ['-I', '-B', '-c', 'import openpyxl, pptx, fitz, playwright.sync_api'], options);
        if (windows) await copyFile(python, join(dirname(python), 'python3.exe'));
      } else {
        await writeFile(join(target, 'INSTALLATION_COMPLETE'), '');
      }
    }
    await writeFile(join(output, '.footprint'), footprint(output, name));
    await writeFile(join(output, '.complete'), versions[name]);
    signal.throwIfAborted();
    await mkdir(dirname(destination), {recursive: true, mode: 0o700});
    if (!lstatSync(dirname(destination)).isDirectory()) throw Error('Unsafe component directory');
    if (existsSync(destination)) {
      const marker = join(destination,'.complete');
      if (!lstatSync(destination).isDirectory() || !lstatSync(marker,{throwIfNoEntry:false})?.isFile() ||
          readFileSync(marker,'utf8') !== versions[name]) throw Error('Not a managed cache');
      await rename(destination, join(stage,'broken'));
    }
    try { await rename(output, destination); }
    catch (err) {
      if (!existsSync(destination) && existsSync(join(stage,'broken'))) await rename(join(stage,'broken'), destination);
      throw err;
    }
    return destination;
  } catch {
    signal.throwIfAborted();
    throw new LocalError('local.component_unavailable');
  } finally {
    await rm(stage, { recursive: true, force: true, maxRetries: 3 });
  }
}
