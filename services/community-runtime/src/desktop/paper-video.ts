import { createHash } from 'node:crypto';
import { mkdtemp, rm, writeFile, stat, readdir, realpath } from 'node:fs/promises';
import { join } from 'node:path';
import { z } from 'zod';
import { authorizedPath, readRegularFile, validateRelativePath } from './artifacts.js';
import type { DesktopTool } from './broker.js';
import type { ActiveLocalRun } from './supervisor.js';
import { openSelected } from './community-attachments.js';
import { confineWindows } from './confinement.js';
import { declareDeliverables, existingDeliveryIssues } from './deliverables.js';
import { LocalError } from './ledger.js';
import { ensureComponent, videoEncoder } from './optional-runtime.js';
import { desktopEnvironment } from './platform.js';
import { runOwnedCommand } from './process.js';
import { publishSerially, type LocalToolOptions } from './tools.js';
import { renderCards, registry, type Card, cardNames, frameRate } from './paper-cards.js';

const prepare = z.object({
  video: z.string().min(1).max(512),
  slides: z.string().min(1).max(512),
  vocabulary: z.string().max(180).regex(/^[^\x00-\x1f]*$/).optional(),
}).strict();
const render = z.object({
  name: z.string().max(120).regex(/^[^<>:"/\\|?*\x00-\x1f]+\.mp4$/i),
  corrections: z.array(z.object({from:z.string().min(1).max(50),to:z.string().max(50)}).strict()).max(100),
  cards: z.array(z.object({
    at: z.number().nonnegative(), kind: z.enum(cardNames),
    text: z.string().min(1).max(80).regex(/^[^<>\x00-\x1f]+$/),
  }).strict()).min(2).max(60),
}).strict();
type Word = [number, number, string];
type Speech = {words:Word[], duration:number};
type Prep = z.infer<typeof prepare>;
const prepared = new WeakMap<ActiveLocalRun,{input:Prep,hash:string,speech:Speech}>();
const sha = (b:Buffer) => createHash('sha256').update(b).digest('hex');

export function paperGuide(message:string, selected:boolean) {
  if (process.platform !== 'win32' || process.arch !== 'x64' || !selected ||
    !/浅色纸感/.test(message) || !/hw-write-title/.test(message)) return '';
  return '当前是 Windows HyperFrames 浅色纸感 H1 整片模板。必须直接使用 prepare_hyperframes 和 render_hyperframes_h1 两步交付，优先于通用脚本说明。先 list_files 核实素材。此版本没有 READYAGENT_INTEGRATION.md，无需尝试读取。按 words 精确起点安排各卡。在讲到好不好看、能不能改、中文、是否稳定时也使用 cloud 切换画面。模板“不联网”指仅从已选技能的本机 registry 取画面组件，不从网上找素材。ReadyAgent 自动准备校验过的公共运行依赖，输入仅在本地处理，无需询问下载许可。用户若另行明确要求禁止任何下载则停止。不要使用 local_shell、render_caption_video 或外部桌面端，不用自己装包、抄脚本、找转写稿或分步等用户确认。必须提供 slides 文件夹。title 的 text 用 中文标题|PPT Skill，英文手写。卡片每字段建议不超过8字，annotate注释不超过4字。按转写和原提示词编排所有组件，使用返回的剪后时间。工具已自动发布，无需再次声明或发布。';
}

const script = "import sys, json, os, wave\nsys.path.insert(0, sys.argv[1])\nfrom faster_whisper import WhisperModel\n\nmodel = WhisperModel(sys.argv[2], device=\"cpu\", compute_type=\"int8\", cpu_threads=4, local_files_only=True)\nsegments, _ = model.transcribe(\"speech.wav\", language=\"zh\", word_timestamps=True,\n    initial_prompt=sys.argv[3], beam_size=4, condition_on_previous_text=False)\nwords = []\nfor s in segments:\n    for w in s.words or []:\n        if w.word.strip():\n            words.append([round(w.start, 3), round(w.end, 3), w.word.strip()])\nwith wave.open(\"speech.wav\") as f:\n    duration = f.getnframes() / f.getframerate()\nprint(json.dumps(dict(words=words, duration=duration), ensure_ascii=False))";
async function command(cwd:string, argv:string[], roots:string[], brokerPort:number, signal:AbortSignal, asr=false) {
  const limits = {maxRssMb:4096, cpuSeconds:0, maxProcesses:6, intervalMs:1000};
  const confined = confineWindows(argv, {readOnly:roots,readWrite:[cwd],windowsStandaloneShell:true,brokerPort,limits});
  const res = await runOwnedCommand(confined,{cwd,signal,limits,timeoutMs:280000,
    env:{...desktopEnvironment(cwd),HF_HUB_OFFLINE:'1',HF_HUB_DISABLE_TELEMETRY:'1',OMP_NUM_THREADS:'4'},
    maxOutputBytes:512*1024});
  if (res.code !== 0) {
    throw new LocalError(asr?'local.transcription_failed':'local.video_encoding_failed');
  }
  return res.stdout;
}

async function snapshot(run:ActiveLocalRun, input:Prep, cwd:string) {
  validateRelativePath(input.video);
  if (!/\.(mp4|mov|m4v)$/i.test(input.video)) throw new LocalError('local.invalid_attachment');
  const match=run.config.attachments?.filter(f=>f.name===input.video);
  const max = 512*1024*1024;
  let bytes:Buffer;
  if (match?.length===1) {
    const file = match[0]!;
    if (file.size>max) throw new LocalError('local.video_limit');
    const fd=await openSelected(file);
    try {bytes=await fd.readFile();} finally {await fd.close();}
    await (await openSelected(file)).close();
  } else {
    const path = await authorizedPath(run.config.workspace,input.video);
    bytes = await readRegularFile(path,max);
    if(await realpath(path)!==path) throw new LocalError('local.invalid_path');
  }
  await writeFile(join(cwd,'source.mp4'),bytes,{flag:'wx'});
  return sha(bytes);
}

// Keep a short natural pause on both sides of a long silence. Use the
// identical source ranges for picture, audio and word timestamps.
export function editSpeech(raw:Speech) {
  const spans:{start:number,end:number}[]=[];
  let start=0, last=0, removed=0;
  const words:Word[]=[];
  for (const [a,b,t] of raw.words) {
    if (a-last>0.62) {
      if(last>0) spans.push({start,end:last+0.14});
      start=a-0.12;
      removed+=start-(last>0?last+0.14:0);
    }
    words.push([a-removed,b-removed,t]);
    last=Math.max(last,b);
  }
  const end=Math.min(raw.duration,last+0.34);
  spans.push({start,end});
  return {words,spans,duration:end-removed};
}

function groups(words:Word[]) {
  const lines:Word[][]=[];
  for(const w of words) {
    const g=lines.at(-1);
    if(!g || w[0]-g.at(-1)![1]>.32 || /[。？！，,]$/.test(g.at(-1)![2]) ||
        g.map(i=>i[2]).join('').length+w[2].length>14) lines.push([w]);
    else g.push(w);
  }
  return lines;
}

export function paperCaptions(words:Word[], corrections:z.infer<typeof render>['corrections']) {
  // Preserve the recognition times at both boundaries of each corrected phrase.
  const chars=words.flatMap(([a,b,t])=>Array.from(t).map((c,i)=>({text:c,start:a+i*(b-a)/t.length,end:a+(i+1)*(b-a)/t.length})));
  for(const {from,to} of corrections) {
    const s=chars.map(w=>w.text).join('');
    for(let i=s.lastIndexOf(from);i>=0;) {
      const offset=Array.from(s.slice(0,i)).length, n=Array.from(from).length;
      const a=chars[offset]!.start,b=chars[offset+n-1]!.end;
      chars.splice(offset,n,...Array.from(to).map((c,j)=>({text:c,start:a+j*(b-a)/to.length,end:a+(j+1)*(b-a)/to.length})));
      if(i===0)break;
      i=s.slice(0,i).lastIndexOf(from);
    }
  }
  return chars.filter((c,i)=>!/[，。！？、；：,!?\s]/.test(c.text) &&
    !(c.text==='.' && !/\d/.test(chars[i+1]?.text??'')));
}

// One decoder per stream. Chaining a separate trim/concat branch for each
// pause can queue the entire uncompressed video in the Windows job.
export function paperFilters(speech:Speech,closingAt?:number) {
  const {spans,duration}=editSpeech(speech);
  function select(rate:number) {
    let elapsed=0;
    return spans.map(({start,end})=>{
      const first=Math.round(start*rate);
      const before=Math.round(elapsed*rate);
      elapsed+=end-start;
      const size=Math.round(elapsed*rate)-before;
      return 'between(n,'+first+','+(first+size-1)+')';
    }).join('+');
  }
  const graph="[0:v]fps="+frameRate+",tpad=stop_mode=clone:stop_duration=0.1,select='"+select(frameRate)+
    "',setpts=N/("+frameRate+"*TB),scale=1040:800:force_original_aspect_ratio=increase,crop=1040:800,setsar=1[out];"+
    "[0:a]aresample=48000,asetnsamples=n=480:p=1,aselect='"+select(100)+"',asetpts=N/SR/TB[a]";
  // Give a late concluding card reading time without moving any spoken cue.
  const extra=closingAt===undefined?0:Math.max(0,Math.ceil((closingAt+1.8-duration)*frameRate));
  return {graph:extra?graph.replace('setsar=1[out]','setsar=1,tpad=stop_mode=clone:stop='+extra+'[out]')
    .replace('asetpts=N/SR/TB[a]','asetpts=N/SR/TB,apad=pad_len='+(extra*48000/frameRate)+'[a]'):graph,
    count:Math.round(duration*frameRate)+extra,duration:duration+extra/frameRate};
}

async function convert(cwd:string,bin:string,port:number,signal:AbortSignal,speech:Speech,closingAt?:number) {
  const {graph,count,duration}=paperFilters(speech,closingAt);
  await command(cwd,[bin,'-nostdin','-v','error','-xerror','-threads','3','-protocol_whitelist','file','-f','mov','-i','source.mp4',
    '-filter_complex_threads','3','-filter_complex',graph,'-map','[out]','-threads','3','-q:v','3','face%05d.jpg',
    '-map','[a]','-ar','48000','-ac','2','edited.wav'],[bin],port,signal);
  const actual=(await readdir(cwd)).filter(n=>/^face\d{5}\.jpg$/.test(n)).length;
  const audio=(await stat(join(cwd,'edited.wav'))).size/(48000*2*2);
  if(actual!==count || Math.abs(audio-duration)>0.05)throw new LocalError('local.paper_truncated');
  return count;
}

async function useScratch<T>(opts:LocalToolOptions, work:(dir:string)=>Promise<T>) {
  const cwd=await mkdtemp(join(opts.privateRoot,'paper-'));
  try {return await work(cwd);}
  finally {await rm(cwd,{force:true,recursive:true,maxRetries:3});}
}

export function paperTools(opts:LocalToolOptions):DesktopTool[] {
  return [{
    name:'prepare_hyperframes', operation:'write', schema:prepare, inputSchema:z.toJSONSchema(prepare),
    description:'Windows HyperFrames 浅色纸感 H1 第一步。video 为工作目录相对路径或视频附件文件名，slides 为配图子目录（含 01.png 起的图片），vocabulary 为按提示提取的专有词，以顿号分隔。自动准备本地组件、转写、去除长停顿，返回剪后时间及转写。请耐心等待，随后直接调用 render_hyperframes_h1。',
    async call(run,args,signal) {
      const input=prepare.parse(args);
      if (!run.config.skillsDir) throw new LocalError('local.invalid_skills_path');
      await registry(run.config.skillsDir);
      const speech=await useScratch(opts,async cwd=>{
        const hash=await snapshot(run,input,cwd);
        const bin=await videoEncoder(signal);
        await command(cwd,[bin,'-nostdin','-v','error','-protocol_whitelist','file','-f','mov','-i','source.mp4',
          '-map','0:a:0','-t','181','-ar','16000','-ac','1','speech.wav'],[bin],opts.brokerPort,signal);
        if((await stat(join(cwd,'speech.wav'))).size>180*32000+512) throw new LocalError('local.video_limit');
        const python=join(await ensureComponent('python',signal),'python');
        const asr=await ensureComponent('asr',signal),model=await ensureComponent('whisper',signal);
        const result=await command(cwd,[join(python,'python.exe'),'-I','-B','-X','utf8','-c',script,asr,model,input.vocabulary || '中文普通话。'],
          [python,asr,model],opts.brokerPort,signal,true);
        const speech:Speech=JSON.parse(result);
        if(!speech.words.length) throw new LocalError('local.no_speech');
        prepared.set(run,{input,hash,speech});
        return editSpeech(speech);
      });
      return {duration:+speech.duration.toFixed(3), words:speech.words.map(([a,,t])=>[+a.toFixed(2),t]), transcript:groups(speech.words).map(g=>[+g[0]![0].toFixed(2),g.map(w=>w[2]).join('')]),
        next:'直接 render_hyperframes_h1。每张卡按此剪后秒数填写 at，按原文校对 corrections，不要再探测环境。'};
    },
  },{
    name:'render_hyperframes_h1', operation:'write', schema:render,inputSchema:z.toJSONSchema(render),
    description:'Windows H1 第二步，真实本机官方组件渲染并自动交付 MP4。name 为成片文件名。corrections 用 from 原转写片段及 to 修改后文字，删口误字幕可填空串。cards 必须按剪后秒数 at 升序，kind 按模板顺序尽量用全，每项 text 为所需短文案，多字段用 | 分开。title=中文标题|手写词；grid=数字（自动九图）；split=两题；checks=三条；frame=文档说明|产品说明；stars=评分标题；metrics=五项；cloud=问题（可重复）；strike=划掉词；replace=旧|新；circle=图序号；mark=高亮句|下句；annotate=短句|关键词|注释；ring=数字|说明；highlight=短句；morph=前|后；end=结论|副标题。自动用定格、推进转场、胶囊字幕，返回每个实际组件的起止时间。渲染需几分钟，请等待。',
    async call(run,args,signal) {
      const job=render.parse(args), state=prepared.get(run);
      if(!state || !run.config.skillsDir) throw new LocalError('local.prepare_hyperframes_first');
      const {input,speech}=state;
      const edited=editSpeech(speech);
      const cards:Card[]=job.cards;
      validateRelativePath(job.name);
      if(cards.some((card,i)=>card.at>=edited.duration || (i>0 && card.at<=cards[i-1]!.at))) throw new LocalError('local.video_timing');
      const slides:string[]=[];
      if(input.slides) {
        for(let i=1;i<=9;i++){
          const relative=input.slides+'/'+String(i).padStart(2,'0')+'.png';
          const data=await readRegularFile(await authorizedPath(run.config.workspace,relative),12*1024*1024);
          if(data.readUInt32BE(0)!==0x89504e47)throw new LocalError('local.invalid_attachment');
          slides.push('data:image/png;base64,'+data.toString('base64'));
        }
      }
      const source=await registry(run.config.skillsDir);
      const browser=await ensureComponent('browser',signal);
      const hf=await ensureComponent('hyperframes',signal);
      const bin=await videoEncoder(signal);
      return useScratch(opts,async cwd=>{
        if(await snapshot(run,input,cwd)!==state.hash)throw new LocalError('local.invalid_attachment');
        const closing=cards.at(-1);
        const count=await convert(cwd,bin,opts.brokerPort,signal,speech,closing?.kind==='end'?closing.at:undefined);
        const timeline=await renderCards({source,cwd,count,cards,slides,browser,hf,signal,
          captions:paperCaptions(edited.words,job.corrections)});
        const report=await command(cwd,[bin,'-nostdin','-v','error','-xerror','-progress','pipe:1',
          '-framerate',String(frameRate),'-threads','3','-i','shot%05d.jpg','-i','edited.wav','-map','0:v','-map','1:a',
          '-threads','5','-c:v','libx264','-crf','18','-preset','veryfast','-pix_fmt','yuv420p','-c:a','aac','-b:a','160k',
          '-af','loudnorm=I=-16:TP=-1.5:LRA=11','-ar','48000','-movflags','+faststart','render.mp4'],[bin],opts.brokerPort,signal);
        if(!report.includes('progress=end') || Number([...report.matchAll(/frame=(\d+)/g)].at(-1)?.[1])!==count)
          throw new LocalError('local.video_encoding_failed');
        const {rename}=await import('node:fs/promises');
        if(job.name!=='render.mp4') await rename(join(cwd,'render.mp4'),join(cwd,job.name));
        return publishSerially(run,async()=>{
          signal.throwIfAborted();
          const {tenant,account,device,employee,conversation}=run.task;
          const mime='video/mp4';
          const artifact=await opts.artifacts.publish({tenant,account,device,employee,conversation,run:run.task.run},cwd,job.name,mime);
          if(!run.deliverables?.some(f=>f.name===job.name))declareDeliverables(run,[...(run.deliverables??[]),{name:job.name,mime,min_bytes:1,text_contains:[]}]);
          run.artifacts.push(artifact);run.artifactsChanged?.();
          const delivery_issues=await existingDeliveryIssues(run,opts.artifacts,{name:job.name,path:job.name});
          return {artifact,delivery_issues,seconds:count/frameRate,components:timeline};
        });
      });
    },
    isError:result=>(result as {delivery_issues:unknown[]}).delivery_issues.length>0,
  }];
}
