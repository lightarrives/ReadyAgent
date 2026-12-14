import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtemp, mkdir, readFile, rm, symlink, utimes, writeFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const root = process.env.COMMUNITY_RUNTIME_TEST_ROOT;
const day = 86400000;
const old = '1111111111111111';
const current = '2222222222222222';
const versions = {python: current, browser: current};
const home = await mkdtemp(join(tmpdir(), 'ra-cache-test-'));
process.env.HOME = process.env.USERPROFILE = process.env.LOCALAPPDATA = home;
const url = pathToFileURL(join(root,'dist/desktop/component-cache.js')).href;
const { useCache, manageCache, cacheRoot, componentStaging } = await import(url);
assert.ok(cacheRoot.startsWith(home));
test.after(async()=>rm(home,{recursive:true,force:true}));
test.beforeEach(async()=>rm(cacheRoot,{recursive:true,force:true}));
async function make(key,name) {
  const dir = join(cacheRoot,key,name);
  await mkdir(dir,{recursive:true});
  await writeFile(join(dir,'.complete'),key);
  await writeFile(join(dir,'data'),'test');
  return dir;
}

test('retire old version after seven days only with a working replacement marker',async()=>{
  const legacy=await make(old,'python');
  const single=await make(old,'browser');
  await new Promise(r=>setTimeout(r,40));
  const fresh=await make(current,'python');
  const now=Date.now();
  assert.equal((await manageCache('sweep',versions,now+6*day)).removed,0);
  assert.equal((await manageCache('sweep',versions,now+8*day)).removed,1);
  assert.ok(!existsSync(legacy) && existsSync(fresh) && existsSync(single));
});

test('idle time, daily scan, staging expiry, manual clear and retained project', async()=>{
  const folder=await make(current,'python');
  const now=Date.now();
  const temp=join(componentStaging,'python','install-abc123');
  await mkdir(temp,{recursive:true});
  await utimes(temp,new Date(now-2*day),new Date(now-2*day));
  assert.equal((await manageCache('sweep',versions,now)).removed,1);
  const marker=join(folder,'.complete');
  await utimes(marker,new Date(now-91*day),new Date(now-91*day));
  assert.equal((await manageCache('sweep',versions,now)).removed,0);
  assert.equal((await manageCache('sweep',versions,now+day)).removed,1);
  const project=join(home,'project','.readyagent-hf');
  await mkdir(project,{recursive:true});
  await writeFile(join(project,'my.mp4'),'sample');
  const fresh=await make(current,'browser');
  const unknown=join(cacheRoot,old,'python');
  await mkdir(unknown,{recursive:true});
  await writeFile(join(unknown,'.complete'),'other');
  if(process.platform!=='win32') await symlink(project,join(fresh,'link'));
  assert.equal((await manageCache('size',versions)).bytes,20);
  assert.equal((await manageCache('clear',versions)).removed,1);
  assert.equal(await readFile(join(project,'my.mp4'),'utf8'),'sample');
  assert.ok(existsSync(unknown));
});

test('a different helper cannot clear a running turn, including between commands',async()=>{
  await make(current,'python');
  const lease=await useCache();
  const other=()=>JSON.parse(execFileSync(process.execPath,['--input-type=module','-e',
    'import {manageCache} from '+JSON.stringify(url)+';console.log(JSON.stringify(await manageCache("clear",'+JSON.stringify(versions)+')))'],
    {encoding:'utf8'}));
  try {
    assert.equal(other().busy,true);
    assert.equal((await manageCache('sweep',versions,Date.now()+100*day)).busy,true);
  } finally { lease.close(); }
  assert.equal(other().removed,1);
});

test('ignore symlinks pointing outside cache', {skip: process.platform==='win32'},async()=>{
  const target=join(home,'outside');
  await mkdir(target,{recursive:true});
  await writeFile(join(target,'.complete'),old);
  await mkdir(join(cacheRoot,old),{recursive:true});
  await symlink(target,join(cacheRoot,old,'browser'));
  assert.equal((await manageCache('clear',versions)).removed,0);
  assert.ok(existsSync(target));
});
