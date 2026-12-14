import { strict as assert } from 'node:assert';
import test from 'node:test';
import { join,resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
const root=resolve(process.env.COMMUNITY_RUNTIME_TEST_ROOT??'.');
const {paperGuide,editSpeech,paperCaptions,paperTools,paperFilters}=await import(pathToFileURL(join(root,'dist/desktop/paper-video.js')));

test('Windows H1 guide only applies to a selected template, not ordinary PPT work',()=>{
  const prompt='浅色纸感 PPT Skill hw-write-title';
  assert.equal(paperGuide(prompt,false),'');
  assert.equal(paperGuide('其他视频 PPT',true),'');
  if (process.platform==='win32' && process.arch==='x64')assert.match(paperGuide(prompt,true),/prepare_hyperframes/);
});
test('paper video keeps both sides of pauses and maps corrections to edited speech',()=>{
  const {words,duration,spans}=editSpeech({duration:5,words:[[0,1,'五部'],[2,3,'稳定']]});
  assert.equal(spans.length,2);
  assert.ok(Math.abs(words[1][0]-1.26)<.001);
  assert.ok(Math.abs(duration-2.6)<.001);
  const captions=paperCaptions(words,[{from:'五部',to:'五项'}]);
  assert.equal(captions.map(w=>w.text).join(''),'五项稳定');
  assert.equal(captions[1].end,1);
  assert.equal(captions[2].start,words[1][0]);
});
test('H1 preserves surrounding speech, avoids orphan subtitles and holds the closing card',async()=>{
  const {coveredPhrases,captionBreaks}=await import(pathToFileURL(join(root,'dist/desktop/paper-cards.js')));
  const words=paperCaptions([[0,1,'3.能不能改？'],[1,3,'这一点最容易被忽略掉了']],[]);
  assert.equal(words.map(w=>w.text).join(''),'3能不能改这一点最容易被忽略掉了');
  const spans=coveredPhrases([{at:0,kind:'cloud',text:'能不能改？'}],words,3);
  assert.equal(spans.length,1);
  assert.ok(spans[0][1]<1.2);
  const lines=captionBreaks(words);
  assert.equal(lines.filter(w=>w.breakAfter).length,2);
  assert.ok(lines.findIndex(w=>w.breakAfter)>5);
  const video=paperFilters({duration:4,words:[[0,4,'结束']]},3.6);
  assert.ok(video.duration>=5.4);
  assert.match(video.graph,/apad=pad_len=/);
  assert.equal(video.count,Math.round(video.duration*24));
});

test('long recordings select a single stream with cumulative frame rounding',()=>{
  const words=Array.from({length:35},(_,i)=>[i*2,i*2+1.222,'测试']);
  const {graph,count,duration}=paperFilters({words,duration:70.6});
  assert.equal(graph.match(/\[0:v\]/g).length,1);
  assert.doesNotMatch(graph,/concat/);
  const ranges=[...graph.split(';')[0].matchAll(/between\(n,(\d+),(\d+)\)/g)];
  assert.equal(ranges.reduce((n,[,a,b])=>n+Number(b)-Number(a)+1,0),count);
  assert.equal(count,Math.round(duration*24));
});
test('renderer rejects markup, injected command fields, paths, and stale task state',async()=>{
  const [,tool]=paperTools({});
  const card={at:0,kind:'title',text:'主题|PPT'};
  const args={name:'示例.mp4',cards:[card,{at:3,kind:'end',text:'总结'}],corrections:[]};
  for(const patch of [{name:'../escape.mp4'},{exe:'pwsh'}, {cards:[card,{...card,text:'<script>'}]}]){
    assert.equal(tool.schema.safeParse({...args,...patch}).success,false);
  }
  await assert.rejects(tool.call({config:{}},args,new AbortController().signal),/prepare_hyperframes_first/);
});

// Opt-in check uses a synthetic clip. No user footage or model is involved.
test('Windows FFmpeg retains all selected frames and both audio boundaries', {
  skip: process.platform!=='win32'||process.env.READYAGENT_VIDEO_TEST!=='1',
},async t=>{
  const {execFileSync}=await import('node:child_process');
  const {mkdtemp,rm}=await import('node:fs/promises');
  const {tmpdir}=await import('node:os');
  const {videoEncoder}=await import(pathToFileURL(join(root,'dist/desktop/optional-runtime.js')));
  const bin=await videoEncoder(new AbortController().signal);
  const cwd=await mkdtemp(join(tmpdir(),'H1时间轴-'));
  t.after(()=>rm(cwd,{recursive:true,force:true}));
  const ff=(...args)=>execFileSync(bin,['-v','error','-nostdin','-xerror',...args],{cwd,windowsHide:true,encoding:'utf8'});
  ff('-f','lavfi','-i','color=c=gray:s=640x360:r=30:d=70.6','-f','lavfi','-i','sine=duration=70.6',
    '-threads','2','-c:v','libx264','-preset','ultrafast','-c:a','aac','source.mp4');
  const {graph,count,duration}=paperFilters({duration:70.6,words:[[0,1,'甲'],[2,27,'乙'],[29,40,'丙'],[42,70.5,'丁']]},65);
  const log=ff('-progress','pipe:1','-threads','2','-i','source.mp4','-filter_complex_threads','2','-filter_complex',graph,
    '-map','[out]','-map','[a]','-f','null','-');
  assert.equal(Number([...log.matchAll(/frame=(\d+)/g)].at(-1)[1]),count);
  assert.ok(Math.abs(Number([...log.matchAll(/out_time_us=(\d+)/g)].at(-1)[1])/1e6-duration)<.06);
});

test('pinned Windows H1 loads all 21 official timelines in offline Chromium', {
  skip: process.platform!=='win32' || !process.env.READYAGENT_H1_SKILLS_ROOT,
}, async t=>{
  const {execFileSync}=await import('node:child_process');
  const {mkdtemp,rm,writeFile,readdir}=await import('node:fs/promises');
  const {tmpdir}=await import('node:os');
  const load=name=>import(pathToFileURL(join(root,'dist/desktop/'+name+'.js')));
  const {videoEncoder,optionalDirectory}=await load('optional-runtime');
  const {registry,cardNames,renderCards}=await load('paper-cards');
  const source=await registry(process.env.READYAGENT_H1_SKILLS_ROOT);
  const cwd=await mkdtemp(join(tmpdir(),'H1组件-'));
  t.after(()=>rm(cwd,{recursive:true,force:true,maxRetries:3}));
  const signal=new AbortController().signal;
  const ff=await videoEncoder(signal);
  const frame=codec=>execFileSync(ff,['-v','error','-f','lavfi','-i','color=c=blue:s=640x360:d=1',
    '-frames:v','1','-threads','1','-c:v',codec,'-f','image2pipe','-'],{cwd,windowsHide:true});
  const slides=Array(9).fill('data:image/png;base64,'+frame('png').toString('base64'));
  const picture=frame('mjpeg');
  const text=['标题|QA','9','公共|专属','甲|乙|丙','文档|产品','评分','甲|乙|丙|丁|戊','问题','划掉','前|后',
    '1','高亮|提示','甲乙|甲|标记','5|项','短句','前|后','结论|说明'];
  const cards=cardNames.map((kind,i)=>({kind,at:i/6,text:text[i]}));
  const count=cards.length*4;
  for(let i=1;i<=count;i++)await writeFile(join(cwd,'face'+String(i).padStart(5,'0')+'.jpg'),picture);
  const timeline=await renderCards({source,cwd,count,cards,slides,signal,browser:optionalDirectory('browser'),
    hf:optionalDirectory('hyperframes'),captions:[{text:'示例',start:0,end:2.5}]});
  assert.equal(new Set(timeline.map(row=>row.name)).size,21);
  assert.equal(timeline.filter(row=>row.name==='hw-frame').length,2);
  assert.equal((await readdir(cwd)).filter(f=>f.startsWith('shot')).length,count);
});
