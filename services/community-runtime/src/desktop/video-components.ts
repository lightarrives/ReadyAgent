import { createHash } from 'node:crypto';
import { createReadStream, createWriteStream, readFileSync } from 'node:fs';
import { chmod, copyFile, cp, rm } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';
import { createGunzip } from 'node:zlib';

const assets = fileURLToPath(new URL('../../assets/optional/video/', import.meta.url));
const platform = process.platform + '-' + process.arch;
const win = process.platform === 'win32';
const requirements = join(assets, 'asr-' + platform + '.txt');
const model = join(assets, 'asr.json');
const ffmpeg = join(assets, 'ffmpeg.json');
const npmComponents = ['hyperframes','remotion','remotion-three'] as const;
export const videoComponents = [...npmComponents, 'ffmpeg', 'asr', 'whisper'] as const;
export type VideoComponent = typeof videoComponents[number];
const binary = (name: string) => name + (win ? '.exe' : '');

export function videoEntry(name: VideoComponent): string {
  switch (name) {
    case 'asr': return 'faster_whisper/__init__.py';
    case 'whisper': return 'model.bin';
    case 'ffmpeg': return binary('ffmpeg');
    case 'hyperframes': return 'node_modules/hyperframes/bin/hyperframes.mjs';
    default: return 'node_modules/@remotion/cli/package.json';
  }
}

export function videoVersion(name: VideoComponent) {
  const hash = createHash('sha256').update('v1/' + name + '/' + platform);
  if (name === 'ffmpeg') {
    const spec = JSON.parse(readFileSync(ffmpeg, 'utf8'));
    for (const tool of ['ffmpeg', 'ffprobe']) hash.update(JSON.stringify(spec[tool + '-' + platform] ?? {}));
  } else if (name === 'whisper') hash.update(readFileSync(model));
  else if (name === 'asr') {
    // Windows pip --target moves ACL-protected temporary directories. Invalidate
    // those old entries so a warm cache also gets the inherited read permissions.
    if (win) hash.update('inherited-wheels-v2');
    if (['darwin-x64', 'darwin-arm64', 'win32-x64'].includes(platform)) hash.update(readFileSync(requirements));
  } else {
    for (const file of ['package.json','package-lock.json']) hash.update(readFileSync(join(assets, name, file)));
  }
  return hash.digest('hex').slice(0,16);
}

export async function digest(path: string) {
  const hash = createHash('sha256');
  for await (const block of createReadStream(path)) hash.update(block);
  return hash.digest('hex');
}

// All commands and manifests come from the installed host. Never execute
// setup code supplied by a skill, project, model, or a package lifecycle hook.
export async function installVideo(name: VideoComponent, output: string, python: string,
    run: (program: string, argv: string[], cwd?: string) => Promise<void>,
    download: (url: string, file: string, hash: string) => Promise<void>) {
  if (name === 'ffmpeg') {
    const spec = JSON.parse(readFileSync(ffmpeg,'utf8'));
    for (const tool of ['ffmpeg','ffprobe']) {
      const key = tool + '-' + platform;
      const path = join(output, binary(tool));
      const item = spec[key];
      await download('https://registry.npmmirror.com/-/binary/ffmpeg-static/b6.1.1/' + key + '.gz', path + '.gz', item.sha256);
      await pipeline(createReadStream(path + '.gz'), createGunzip(), createWriteStream(path, {flags:'wx'}));
      if (await digest(path) !== item.binary) throw Error('Invalid binary');
      await rm(path + '.gz');
      await chmod(path, 0o755);
    }
  } else if (name === 'whisper') {
    for (const row of JSON.parse(readFileSync(model,'utf8'))) {
      if (!/^[\w.-]+$/.test(row.name) || row.url !== 'https://file.zbwork.cn/readyagent/skills/runtime/faster-whisper-small/536b0662742c/' + row.name) throw Error('Invalid model');
      await download(row.url, join(output, row.name), row.sha256);
    }
  } else if (name === 'asr') {
    const wheels = win ? join(dirname(output), 'wheels') : output;
    await run(python, ['-I','-m','pip','--isolated','--disable-pip-version-check','install','--index-url',
      'https://mirrors.huaweicloud.com/repository/pypi/simple','--only-binary=:all:','--no-cache-dir','--no-deps',
      '--require-hashes','--no-compile','--target',wheels,'-r',requirements]);
    // Create fresh directories under payload; never change a user's existing ACLs.
    if (win) await cp(wheels, output, {recursive:true, force:false});
  } else {
    const npm = join(dirname(process.execPath), win ? 'node_modules/npm/bin/npm-cli.js' : '../lib/node_modules/npm/bin/npm-cli.js');
    for (const file of ['package.json','package-lock.json']) await copyFile(join(assets,name,file),join(output,file));
    await run(process.execPath,[npm,'ci','--ignore-scripts','--no-audit','--no-fund','--no-update-notifier',
      '--include=optional','--registry=https://registry.npmmirror.com/', '--cache',join(dirname(output),'npm-cache')],output);
  }
}

export function videoEnvironment(paths: Partial<Record<VideoComponent,string>>, env: NodeJS.ProcessEnv) {
  env.READYAGENT_SHARED_CACHE = '1';
  if (paths.ffmpeg) env.PATH = paths.ffmpeg + (win ? ';' : ':') + env.PATH;
  if (paths.asr) {
    env.READYAGENT_ASR_PACKAGES = paths.asr;
    env.PYTHONPATH = paths.asr;
  }
  if (paths.whisper) {
    env.READYAGENT_WHISPER_MODEL = paths.whisper;
    env.HF_HUB_OFFLINE = '1';
    env.HF_HUB_DISABLE_TELEMETRY = '1';
  }
  if (paths.hyperframes) {
    env.READYAGENT_HYPERFRAMES_MODULES = join(paths.hyperframes,'node_modules');
    env.NODE_PATH = [env.READYAGENT_HYPERFRAMES_MODULES, env.NODE_PATH].filter(Boolean).join(win ? ';' : ':');
  }
  const remotion = paths.remotion ?? paths['remotion-three'];
  if (remotion) {
    env.READYAGENT_REMOTION_MODULES = join(remotion,'node_modules');
    env.NODE_PATH = [env.READYAGENT_REMOTION_MODULES,env.NODE_PATH].filter(Boolean).join(win ? ';' : ':');
  }
  if (paths.ffmpeg) env.READYAGENT_FFMPEG_DIR = paths.ffmpeg;
}
