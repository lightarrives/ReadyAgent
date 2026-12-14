import test from 'node:test';
import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, open, readFile, readdir, realpath, rm, symlink, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, basename } from 'node:path';
import { pathToFileURL } from 'node:url';
const root = process.env.COMMUNITY_RUNTIME_TEST_ROOT;
const { selectAttachments, attachmentGuide, attachmentInput, attachmentTools } =
  await import(pathToFileURL(join(root, 'dist/desktop/community-attachments.js')));
const { authorizedPath } = await import(pathToFileURL(join(root, 'dist/desktop/artifacts.js')));
const [range, prepare] = attachmentTools();
const signal = new AbortController().signal;

test('Dart Windows whole-second timestamps do not mask changes after selection', async () => {
  const temp = await realpath(await mkdtemp(join(tmpdir(), 'community-time-')));
  try {
    const state = join(temp, 'private', 'employee');
    const path = join(temp, '剪辑字幕.txt');
    const seconds = 1700000000;
    await writeFile(path, 'one');
    await utimes(path, seconds, seconds + 0.75);
    const file = {name: basename(path), path, size: 3, modifiedMs: seconds * 1000};
    await assert.rejects(selectAttachments(state, [{...file, modifiedMs: file.modifiedMs + 1000}]));
    await assert.rejects(selectAttachments(state, [{...file, modifiedMs: file.modifiedMs + 137}]));
    if (process.platform !== 'win32') {
      await assert.rejects(selectAttachments(state, [file]));
      return;
    }
    const run = {config: {attachments: await selectAttachments(state, [file])}};
    assert.equal((await range.call(run, {id: 1}, signal)).content, 'one');
    await writeFile(path, 'two');
    await utimes(path, seconds, seconds + 0.875);
    await assert.rejects(range.call(run, {id: 1}, signal));
  } finally { await rm(temp, {recursive: true, force: true}); }
});

test('5 GiB external attachment sends metadata only, supports random access and scopes IDs to the turn', async () => {
  const temp = await realpath(await mkdtemp(join(tmpdir(), 'community-attach-')));
  try {
    const workspace = join(temp, 'workspace'), state = join(temp, 'private', 'employee');
    await mkdir(workspace);
    await mkdir(state, {recursive: true});
    const path = join(temp, 'recording.mp3');
    const size = 5 * 1024 ** 3 + 17;
    const fd = await open(path, 'wx');
    try {
      if (process.platform === 'win32') execFileSync('fsutil.exe', ['sparse', 'setflag', path]);
      await fd.write(Buffer.from('tail'), 0, 4, size - 4);
    } finally { await fd.close(); }
    const file = attachmentInput.parse({name: basename(path), path, size});
    const attachments = await selectAttachments(state, [file]);
    const run = {config: {workspace, attachments}};
    assert(!attachmentGuide(workspace, attachments).includes(temp));
    const page = await range.call(run, {id: 1, offset: size - 4, encoding: 'base64'}, signal);
    assert.equal(Buffer.from(page.content, 'base64').toString(), 'tail');
    assert.equal(page.next_offset, size);
    assert.equal(page.eof, true);
    assert.deepEqual(await readdir(workspace), []);
    await assert.rejects(range.call({config: {workspace}}, {id: 1}, signal));
    await assert.rejects(selectAttachments(state, [{...file, size: size - 1}]));
    const linkDirectory = join(workspace, 'linked-directory');
    await symlink(temp, linkDirectory, process.platform === 'win32' ? 'junction' : 'dir');
    const link = join(linkDirectory, basename(path));
    await assert.rejects(selectAttachments(state, [{...file, path: link}]));
    await writeFile(path, 'moved');
    await assert.rejects(range.call(run, {id: 1}, signal));
  } finally { await rm(temp, { recursive: true, force: true }); }
});

test('workspace tools get original relative paths or one on-demand external copy', async () => {
  const temp = await realpath(await mkdtemp(join(tmpdir(), 'community-stage-')));
  try {
    const workspace = join(temp, 'workspace'), state = join(temp, 'private', 'employee');
    await mkdir(workspace);
    await mkdir(state, {recursive: true});
    const files = [];
    await mkdir(join(workspace, '资料'));
    for (const path of [join(workspace, '资料', 'in.txt'), join(temp, 'out.txt')]) {
      const bytes = Buffer.from('a本地文件');
      await writeFile(path, bytes);
      files.push({name: basename(path), path, size: bytes.length});
    }
    const run = {config: {workspace, attachments: await selectAttachments(state, files)}};
    assert(attachmentGuide(workspace, run.config.attachments).includes('"path":"资料/in.txt"'));
    const original = (await prepare.call(run, {id: 1}, signal)).path;
    assert.equal(original, '资料/in.txt');
    assert.equal(await authorizedPath(workspace, original), files[0].path);
    const page = await range.call(run, {id: 2, length: 3}, signal);
    assert.equal(page.content, 'a');
    assert.equal(page.next_offset, 1);
    const copies = await Promise.all([prepare.call(run, {id: 2}, signal), prepare.call(run, {id: 2}, signal)]);
    assert.equal(copies[0].path, copies[1].path);
    assert.equal(await readFile(await authorizedPath(workspace, copies[0].path), 'utf8'), 'a本地文件');
    const privateFile = join(state, 'private.txt');
    await writeFile(privateFile, 'x');
    await assert.rejects(selectAttachments(state, [{name:'private.txt', path:privateFile, size:1}]));
  } finally { await rm(temp, {recursive: true, force: true}); }
});
