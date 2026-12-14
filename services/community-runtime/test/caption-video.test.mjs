import assert from 'node:assert/strict';
import test from 'node:test';
import { execFileSync } from 'node:child_process';
import { mkdtemp, mkdir, realpath, rm, stat, readdir, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
const mod = name => import(pathToFileURL(join(process.env.COMMUNITY_RUNTIME_TEST_ROOT, 'dist/desktop', name + '.js')));
const { captionVideoTool } = await mod('caption-video');
const { videoEncoder } = await mod('optional-runtime');
const { selectAttachments } = await mod('community-attachments');
const { ArtifactStore } = await mod('artifacts');
const { verifyLocalDeliverables } = await mod('deliverables');
const { exportCommunityArtifacts } = await mod('community-artifacts');
const args = { id: 1, name: '口播.mp4', captions: [{ text: '先选模板' }, { text: '再加字幕' }] };
const signal = new AbortController().signal;

test('caption inputs cannot inject filenames, ASS commands or select arbitrary files', async () => {
  const tool = captionVideoTool({});
  for (const patch of [{ name: '../bad.mp4' }, { name: 'C:\\a.mp4' }, { path: 'bad' },
    { captions: [{ text: '{\\p1}x' }] }, { captions: [{ text: 'x\nDialogue: y' }] }, { duration: 301 }]) {
    assert.equal(tool.schema.safeParse({ ...args, ...patch }).success, false);
  }
  await assert.rejects(tool.call({ config: {} }, args, signal), /invalid_attachment/);
  await assert.rejects(tool.call({ config: {} }, { ...args, name: 'CON.mp4' }, signal), /invalid_path/);
});

// Opt in because the first run downloads the pinned Windows encoder.
test('Windows sandbox aligns, trims and delivers a decodable captioned MP4 without a project tree', {
  skip: process.platform !== 'win32' || process.env.READYAGENT_VIDEO_TEST !== '1',
}, async () => {
  const base = await realpath(await mkdtemp(join(tmpdir(), '视频 QA-')));
  try {
    const privateRoot = join(base, 'private', 'employee');
    await mkdir(privateRoot, { recursive: true });
    const artifacts = new ArtifactStore(join(privateRoot, 'artifacts'));
    const tool = captionVideoTool({ privateRoot, artifacts, brokerPort: 40001 });
    const path = join(base, '视频 1.mp4');
    const ff = await videoEncoder(signal);
    const ffmpeg = (...values) => execFileSync(ff, ['-nostdin', '-v', 'error', ...values], { windowsHide: true });
    ffmpeg('-f', 'lavfi', '-i', 'color=c=gray:s=640x360:d=3', '-f', 'lavfi', '-i', 'sine=duration=3', '-c:v', 'libx264', '-c:a', 'aac', path);
    const attachments = await selectAttachments(privateRoot, [{ name: '视频 1.mp4', size: (await stat(path)).size, path }]);
    const task = { tenant: 't', account: 'a', device: 'd', employee: 'e', conversation: 'c', run: 'r' };
    const run = { config: { attachments }, task, artifacts: [] };
    const rendered = await tool.call(run, { ...args, start: 0.5, duration: 2 }, signal);
    assert.ok(rendered.estimated && Math.abs(rendered.seconds - 2) < 0.1);
    await verifyLocalDeliverables(run, artifacts);
    const [file] = await exportCommunityArtifacts(artifacts, task, join(privateRoot, 'outputs'), run.artifacts);
    assert.equal(file.mime, 'video/mp4');
    ffmpeg('-xerror', '-i', file.path, '-map', '0:v', '-map', '0:a', '-f', 'null', '-');
    const pixels = ffmpeg('-i', file.path, '-frames:v', '1', '-vf', 'crop=500:140:710:864', '-pix_fmt', 'gray', '-f', 'rawvideo', '-');
    assert.ok(pixels.some(v => v < 40) && pixels.some(v => v > 220));
    const cue = { text: '字幕', start: 0, end: 1 };
    const fixed = await tool.call(run, { ...args, name: '定稿.mp4', captions: [cue] }, signal);
    assert.equal(fixed.estimated, false);
    await assert.rejects(tool.call(run, { ...args, captions: [cue, cue] }, signal), /video_timing/);
    await writeFile(path, 'changed');
    await assert.rejects(tool.call(run, args, signal), /invalid_attachment/);
    assert.equal(run.artifacts.length, 2);
    assert.ok(!(await readdir(privateRoot)).some(name => name.startsWith('clip-')));
  } finally { await rm(base, { recursive: true, force: true, maxRetries: 3 }); }
});
