import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtemp, mkdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';

const root = resolve(process.env.COMMUNITY_RUNTIME_TEST_ROOT ?? '.');
const load = name => import(pathToFileURL(join(root, 'dist', name + '.js')));
const { shellLimits, COMMAND_LIMITS } = await load('desktop/resources');
const { limitsPrelude } = await load('pool/process-limits');
const GiB = 1024 ** 3;
const hf = ['python', 'ffmpeg', 'browser', 'hyperframes'];
const render = 'python3 hf-skill/runtime/tools.py edit --offline -- render film -o out.mp4 --workers 1';

async function selection(t, code) {
  const dir = await mkdtemp(join(tmpdir(), 'video-limits-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  await mkdir(join(dir, code));
  return dir;
}

test('video renders keep process and time supervision, memory scales to 8 GiB', async t => {
  const dir = await selection(t, 'hyperframes');
  for (const [ram, maxRssMb] of [[4, 2048], [8, 4096], [16, 8192], [32, 8192]]) {
    const limits = await shellLimits(dir, hf, render, ram * GiB);
    assert.deepEqual(limits, { cpuSeconds: 0, maxRssMb, maxProcesses: 32, intervalMs: 1000 });
    assert.doesNotMatch(limitsPrelude(['run'], { ...limits, nofile: 1024 }).join(' '), /ulimit -t/);
  }
  const fred = await selection(t, 'fredtalk');
  for (const engine of ['remotion', 'remotion-three']) {
    assert.equal((await shellLimits(fred, ['browser', 'ffmpeg', engine], 'node remotion render Main out.mp4')).cpuSeconds, 0);
  }
  const vip = await selection(t, 'claude-video-editing-skills');
  assert.equal((await shellLimits(vip, ['python', 'browser', 'ffmpeg'], 'python .\\render.py')).cpuSeconds, 0);
});

test('unrelated skills, mixed selections, setup, transcription and ordinary shell stay at default limits', async t => {
  assert.deepEqual(COMMAND_LIMITS, { cpuSeconds: 60, maxRssMb: 1024, maxProcesses: 32, intervalMs: 1000 });
  const dir = await selection(t, 'hyperframes');
  for (const cmd of ['python runtime/tools.py edit --asr', 'python runtime/prepare.py edit', 'ffmpeg -version', 'echo render']) {
    assert.equal(await shellLimits(dir, hf, cmd), COMMAND_LIMITS);
  }
  assert.equal(await shellLimits(dir, ['python', 'browser', 'ffmpeg'], render), COMMAND_LIMITS);
  assert.equal(await shellLimits(undefined, hf, render), COMMAND_LIMITS);
  assert.equal(await shellLimits(await selection(t, 'ppt'), hf, render), COMMAND_LIMITS);
  await mkdir(join(dir, 'other'));
  assert.equal(await shellLimits(dir, hf, render), COMMAND_LIMITS);
});

test('Windows helper starts a confined process with the render budget', { skip: process.platform !== 'win32' }, async t => {
  const { confineWindows } = await load('desktop/confinement');
  const { desktopEnvironment } = await load('desktop/platform');
  const dir = await selection(t, 'hyperframes');
  const limits = await shellLimits(dir, hf, render, 32 * GiB);
  const grants = { readOnly: [], readWrite: [dir], brokerPort: 34567 };
  const args = confineWindows([process.execPath, '-e', 'process.stdout.write("ok")'], { ...grants, limits });
  assert.ok(args.includes('--video-render-mb'));
  assert.equal(args[args.indexOf('--video-render-mb') + 1], '8192');
  assert.ok(!args.includes('--cpu-seconds'));
  assert.ok(!confineWindows([process.execPath, '-v'], grants).includes('--video-render-mb'));
  const result = spawnSync(args[0], args.slice(1), { cwd: dir, env: desktopEnvironment(dir), encoding: 'utf8', timeout: 25000 });
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, 'ok');
});
