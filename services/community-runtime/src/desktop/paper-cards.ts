import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { cp, readFile, writeFile } from 'node:fs/promises';
import { unzipSync, strFromU8 } from 'fflate';
import { chromium } from 'playwright';
import { authorizedPath, readRegularFile } from './artifacts.js';
import { LocalError } from './ledger.js';
import { desktopEnvironment } from './platform.js';
import { digest } from './video-components.js';

export const frameRate = 24;
const registryNames = {
  title:'hw-write-title', grid:'stagger-cascade', split:'split-tilt-cards', checks:'marker-checklist-card',
  frame:'hw-frame', stars:'star-rating-fill', metrics:'grid-card-assemble', cloud:'hw-text-cloud',
  strike:'hw-underline', replace:'strikethrough-replace', circle:'hw-callout-circle', mark:'marker-highlight',
  annotate:'vox-annotate', ring:'conic-progress-ring', highlight:'inline-highlight', morph:'morph-text', end:'lt-soft-pill',
} as const;
export const cardNames=Object.keys(registryNames) as [keyof typeof registryNames,...(keyof typeof registryNames)[]];
export type Card={at:number,kind:keyof typeof registryNames,text:string};
type Caption={text:string,start:number,end:number};
type Source=Record<string,string>;
const extras=['freeze-frame-dressing','number-pop-in','transitions-push','caption-pill-karaoke'];

// The renderer can run only this reviewed registry revision. No HTML, JS,
// URLs or executable paths from the model, workspace or a replacement ZIP.
export async function registry(root:string) {
  const bytes=await readRegularFile(await authorizedPath(root,'hyperframes/runtime/sources.zip'),64*1024*1024);
  if(createHash('sha256').update(bytes).digest('hex')!=='fcce057c62abaff349a55cdd0757b9eb2a6daaa276f1deb48a1f314550b6d709')
    throw new LocalError('local.hyperframes_registry_version');
  const names=[...Object.values(registryNames),...extras];
  const files=unzipSync(bytes,{filter:entry=>entry.name.startsWith('registry/') &&
    (names.some(k=>entry.name.endsWith('/'+k+'/'+k+'.html')) || entry.name.endsWith('/hw-write-title/assets/baked/caveat-pen.js'))});
  const source:Source={};
  for(const [name,value] of Object.entries(files)) source[name.split('/').at(-1)!]=strFromU8(value);
  if(!source['caveat-pen.js'] || names.some(n=>!source[n+'.html'])) throw new LocalError('local.hyperframes_registry_incomplete');
  return source;
}

const json=(data:unknown)=>JSON.stringify(data).replaceAll('<','\\u003c').replaceAll('>','\\u003e');
const esc=(s:string)=>s.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;');
const css=`
html,body{margin:0;overflow:hidden;color:#1f5e4a}
*{font-family:"Microsoft YaHei",sans-serif!important}
:root{--fg:#1f5e4a;--bg:transparent;--brand:#a7d96c;--accent:#83bd4b;--surface:#f4f9e4;--muted:#526f64;--border:#b5d4b2}
body,#root{background:transparent!important}
.sc-grid{width:98%!important;height:96%!important;gap:12px!important;grid-template-columns:repeat(3,1fr)!important}
.sc-tile{background-size:cover!important;background-position:center!important;border-radius:9px!important}
.sc-tile-index,.sc-tile:after,.stc-slot,.stc-badge-pos,#mcc-mid,#mcc-rest,#mcc-ul{display:none!important}
.stc-label{font-size:56px!important;letter-spacing:0!important;text-wrap:balance;white-space:normal!important;line-height:1.4!important;text-align:center;color:#1f5e4a!important}
.stc-card{background:#eff6dc!important;padding:18px!important;justify-content:center!important;align-items:center!important;display:flex!important}
.stc-card-b{background:#dff1df!important}.stc-stage{padding:0 3%!important}.stc-wing{max-width:44cqw!important;height:72cqh!important}
.mcc-card{width:94cqw!important;height:94cqh!important;aspect-ratio:auto!important;background:transparent!important;box-shadow:none!important}
.mcc-label,.mcc-value{font-size:54px!important;top:0!important;font-weight:700}.mcc-rule{top:12cqh!important}.mcc-check{top:2cqh!important}
#mcc-top,.mcc-value{display:none!important}.mcc-label{left:4cqw!important}#mcc-line2,#mcc-ellipse{display:none}
#mcc-row1{top:15cqh!important}#mcc-row2{top:41cqh!important}#mcc-row3{top:67cqh!important}
#hw-fr-caption{font-size:128px!important;line-height:1.2!important;font-weight:700}
.srf-stars{width:87cqw!important}.srf-fill{color:#21604c!important}
.gca-label{font-size:54px!important;font-weight:700!important;color:#174936!important}
.gca-card{background:#f1f7df!important;border:2px solid #c9dcbf!important}.gca-stage{width:91cqw!important}
#hw-tc-text{font-weight:bold;white-space:pre-line}
#hw-un-m1,#hw-un-m3,#hw-un-scene div:not(:nth-child(2)){display:none}
#hw-un-scene{background:transparent!important;color:#1f5e4a}#hw-un-scene div:nth-child(2){font:bold 226px/1 "Microsoft YaHei";top:410px!important;left:480px}
#hw-un-m2{width:1010px!important;height:80px!important;--hw-mark-color:#adc978}
.hf-catalog-strikethrough-replace{font-size:76px!important;grid-auto-flow:row!important;gap:65px!important;color:#1f5e4a!important}
.hf-catalog-strikethrough-replace i{top:18%!important;width:100%!important}strong{color:#238253!important}
#hw-co-target,.hw-co-label{display:none!important}#hw-co-demo{left:55px!important;top:176px!important;transform:scale(2.6);transform-origin:0 0;--hw-co-ink:#bffc76;--hw-co-accent:#bffc76}
.mh-text{font-size:64px!important;letter-spacing:0!important;color:#174936!important;white-space:nowrap}
.va-text{font-size:60px!important;letter-spacing:0!important}.va-anno{left:-8%!important}.va-note{color:#23694e!important;right:0!important;max-width:70cqw!important;font-size:50px!important;letter-spacing:0!important;white-space:nowrap}
.ring-label{font-size:122px!important}.hf-inline-highlight{font-size:108px;font-weight:800}
#morph-display,#morph-a,#morph-b{font-size:210px!important;font-weight:bold}
.safe-zone{bottom:25px!important}.caption-pill{background:#173e32fa!important;border-radius:90px!important}.caption-word{letter-spacing:0!important}
.lt{left:50%!important;bottom:40px!important;translate:-50% 0;white-space:nowrap}.lt-name{font-size:55px!important;color:#1f5e4a!important}.lt-role{font-size:36px!important}.lt-dot{background:#8ace5a!important}
.hf-transition-number-pop-in span{font-size:210px!important;color:#1f5e4a!important}small{font-size:76px!important}
`;
const policy='<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\'; style-src \'unsafe-inline\'; img-src data:; frame-src \'self\' about:; base-uri \'none\'; form-action \'none\'">';
function component(source:Source,name:string,gsap:string,parts:string[],photos:string[],words:Caption[],duration:number) {
  let body=source[name+'.html']!.replace(/<!--[\s\S]*?-->/g,'');
  const fragment=body.match(/<template>([\s\S]*)<\/template>/);
  if(fragment)body=fragment[1]!;
  body=body.replace(/<script[^>]* src="[^"]+"[^>]*><\/script>|<link[^>]*>|@import[^;]+;|<!doctype html>/gi,'')
    .replaceAll('#602640','#1F5E4A').replaceAll('#26241f','#1F5E4A').replaceAll('#ffb020','#94c745');
  const [a='',b='',c='']=parts;
  let style='',vars:Record<string,unknown>={};
  const inline=(s:string)=>json(s);
  switch(name) {
    case 'hw-write-title':
      body=body.replace('"write it on"',()=>inline(b||a)).replace('fontSize: 170','fontSize: 342').replace('scheme: "chalk"','scheme: "ink"');
      break;
    case 'number-pop-in': vars={value:a.replace(/[^0-9]/g,'') || String(photos.length),unit:'个'};break;
    case 'stagger-cascade':
      vars={itemCount:photos.length,stagger:105,direction:'down'};
      style=photos.map((url,i)=>'.sc-tile:nth-child('+(i+1)+'){background-image:url('+url+')!important}').join('');
      break;
    case 'split-tilt-cards':vars={label_a:a,label_b:b,badge_a:' ',badge_b:' '};break;
    case 'marker-checklist-card':
      vars={top:'　',mid:'　',circled:'　',rest:'　',l1:a,l2:b,l3:c,v1:'　',v2:'　',v3:'　'};
      body=body.replace('1.9 + i * 0.55','0.24 + i * 1.12');break;
    case 'hw-frame':
      body=body.replace('src: null','src: '+json(photos[Number(b)-1]||photos[6]||null)).replace('480, y: 180, w: 960, h: 620','156, y: 34, w: 1608, h: 802').replace('"our trip!"',()=>inline(a)).replaceAll('#f4f2ec','#1F5E4A').replaceAll('#1b1a1e','transparent');break;
    case 'star-rating-fill':vars={showValue:'no',rating:4};break;
    case 'grid-card-assemble':vars={items:parts.join(','),columns:2,cues:'0.02,0.16,0.30,0.44,0.58'};break;
    case 'hw-text-cloud':
      body=body.replace('"what are you looking at?"',()=>inline(parts.join('\n'))).replace('x: 620','x: 145').replace('y: 180','y: 103')
        .replace('w: 560','w: 1630').replace('h: 300','h: 790').replace('fontSize: 58','fontSize: '+(a.length>7?146:181));
      break;
    case 'hw-underline':body=body.replace('cross this out',()=>esc(a));break;
    case 'strikethrough-replace':body=body.replace('>Slow<',()=>'>'+esc(a)+'<').replace('>Fast<',()=>'>'+esc(b)+'<');break;
    case 'hw-callout-circle':
      style='#hw-co-scene{background:url('+(photos[Number(a.replace(/\D/g,''))-1]||photos[0])+') center/cover!important}';
      body=body.replaceAll('"look here!"','""').replace('connector: true','connector: false');break;
    case 'marker-highlight':vars={text:a,emphasis_word:a,draw_at:0.33};break;
    case 'vox-annotate':vars={text:a,keyword:b,note:c,draw_at:0.4};break;
    case 'conic-progress-ring':vars={progress:100,label:a};break;
    case 'inline-highlight':vars={tint:'green',thickness:'thick'};body+='<span class="hf-inline-highlight">'+esc(a)+'</span>';break;
    case 'morph-text':
      body=body.replace(/<ol id="morph-words"[^>]*>[\s\S]*?<\/ol>/,()=>'<ul hidden id="morph-words"><li>'+esc(a)+'</li><li>'+esc(b)+'</li></ul>');break;
    case 'lt-soft-pill':body=body.replace('Dr. Maya Chen',()=>esc(a)).replace('Host · Neuroscientist',()=>esc(b));break;
    case 'caption-pill-karaoke':
      body=body.replace(/var TRANSCRIPT = \[[\s\S]*?\];/,()=>'var TRANSCRIPT = '+json(captionBreaks(words))+';')
        .replace('DURATION = 8','DURATION = '+duration).replaceAll('#A6A6A6','#fffef4').replaceAll('#1C1E1D','#bcfb81')
        .replace('BASE_FONT_SIZE = 72','BASE_FONT_SIZE = 55').replace('WORD_SPACING = 16','WORD_SPACING = 2')
        .replace('MAX_WORDS_PER_GROUP = 4','MAX_WORDS_PER_GROUP = 14').replace('GROUP_END_BUFFER = 0.3','GROUP_END_BUFFER = 0.12')
        .replaceAll('.toLowerCase()','')
        .replace(/var hasPunctuation = .*?;/,'var hasPunctuation = false;')
        .replace('pauseDuration >= PAUSE_THRESHOLD','word.breakAfter === true');break;
    case 'transitions-push':
      style='#title-card,#outro-card,.info-bar,.scene-inner>*{display:none!important}#s1,#s2{background:#ebf4df!important;font:bold 132px "Microsoft YaHei";color:#194937}';
      body+='<script>document.getElementById("s1").textContent='+inline(a)+';document.getElementById("s2").textContent='+inline(b)+'</script>';break;
  }
  // Three primitives ship their authored integration tweens in the HTML recipe.
  const recipe=source[name+'.html']!.match(/Timeline integration:([\s\S]*?)-->/);
  if(recipe){
    style+='body{display:grid;place-items:center;height:100vh}';
    body+='<script>var tl=gsap.timeline({paused:true}),startTime=0.02;'+recipe[1]+';window.__timelines["'+name+'"]=tl;</script>';
  }
  const pen=name==='hw-write-title'?source['caveat-pen.js']:'';
  return '<!doctype html><meta charset="utf-8">'+policy+'<script>'+gsap+'\n</script><script>'+pen+
    '\nwindow.__timelines={};window.__hyperframes={getVariables:()=>('+json(vars)+')}</script>'+body+'<style>'+css+style+'</style>';
}

const screen = `<!doctype html>${policy}
<style>
body{background:linear-gradient(119deg,#d4ead8,#ecf3de 54%,#f6ecd8);margin:0;height:100vh;overflow:hidden;font-family:"Microsoft Yahei";color:#174936}
#face,#paper{position:absolute;top:82px;border-radius:34px;box-shadow:0 14px 40px #24462b20;overflow:hidden;height:800px}
#face{left:55px;width:1040px;outline:8px solid #fffef6}
#paper{left:1126px;width:740px;background:#fffef6}
iframe{position:absolute;border:0;transform-origin:0 0;top:0;left:0}
#label{position:absolute;top:80px;width:100%;font-weight:bold;line-height:1.4;text-align:center;font-size:70px;text-wrap:balance}
#photo{width:100%;height:100%;object-fit:cover}
</style><div id="face"><img id="photo"></div><div id="paper"><div id="label"></div></div><div id="overlay"></div>
<script>
const animations=new Map();
window.mount=async({name,html,host,x,y,w,h,sx,sy})=>{
  const box=document.getElementById(host);
  const frame=document.createElement('iframe');
  frame.style.cssText='width:'+w+'px;height:'+h+'px;left:'+x+'px;top:'+y+'px;transform:scale('+sx+','+sy+')';
  const loaded=new Promise(r=>frame.onload=r);
  frame.srcdoc=html;
  box.append(frame);
  await loaded;
  const win=frame.contentWindow;
  const tl=Object.values(win.__timelines||{})[0];
  if(!tl || !tl.duration())throw Error('Missing timeline '+name);
  tl.pause(0);
  animations.set(frame,{name,frame,tl,host});
};
window.change=({title,end})=>{
  for(const [frame,o] of animations)if(o.host==='paper'||o.name==='transitions-push'){
    frame.remove(); animations.delete(frame);
  }
  const label=document.getElementById('label');
  label.textContent=title;
  label.style.fontSize=Math.min(76,Math.floor(660/Math.max(1,title.length)))+'px';
  document.getElementById('paper').style.display=end?'none':'block';
  document.getElementById('face').style.left=end?'440px':'55px';
};
window.draw=async({picture,times,slide})=>{
  document.getElementById('face').style.transform='translateX('+slide+'px)';
  const img=document.getElementById('photo');
  if(picture){img.src='data:image/jpeg;base64,'+picture;await img.decode()}
  for(const {name,frame,tl} of animations.values()){
    const t=times[name];
    frame.style.visibility=t==null?'hidden':'visible';
    if(t!=null)tl.seek(Math.min(t,tl.duration()),false);
  }
};
</script>`;

// Balance runs of continuous speech so the last one or two characters
// don't get their own subtitle. Keep individual karaoke timings intact.
export function captionBreaks(words:Caption[]) {
  const result=words.map(w=>({...w,breakAfter:false}));
  let start=0;
  for(let i=0;i<result.length;i++){
    const next=result[i+1];
    if(next && (next.start-result[i]!.end<.3 || i-start<2 || result.length-i<=3))continue;
    const n=i-start+1, lines=Math.ceil(n/14);
    for(let j=1;j<=lines;j++)result[start+Math.round(j*n/lines)-1]!.breakAfter=true;
    start=i+1;
  }
  return result;
}

// Hide only the spoken phrase already on the note, never the full scene.
export function coveredPhrases(cards:Card[],words:Caption[],duration:number) {
  const intervals:[number,number][]=[];
  const chars=words.map(w=>w.text).join('');
  for(const [i,card] of cards.entries()){
    const end=cards[i+1]?.at??duration;
    for(const phrase of card.text.split('|')){
      const key=phrase.replace(/[，。！？、；：,!?\s]/g,'');
      if(key.length<3)continue;
      const pos=chars.indexOf(key,words.findIndex(w=>w.start>=card.at-.35));
      if(pos<0)continue;
      const first=words[Array.from(chars.slice(0,pos)).length];
      const last=words[Array.from(chars.slice(0,pos+key.length)).length-1];
      if(first && last && first.start>=card.at-.35 && last.end<=end+.35)
        intervals.push([Math.max(card.at,first.start-.06),Math.min(end,last.end+.1)]);
    }
  }
  return intervals;
}

type Scene={source:Source,cwd:string,count:number,cards:Card[],slides:string[],browser:string,hf:string,signal:AbortSignal,captions:Caption[]};
export async function renderCards({source,cwd,count,cards,slides,browser,hf,signal,captions}:Scene) {
  // The cache inherits per-job AppContainer ACLs. Launching in place can crash
  // Chromium's sandboxed Windows child processes before the first frame.
  const bin=join(cwd,'renderer');
  await cp(join(browser,'chromium_headless_shell-1243/chrome-headless-shell-win64'),bin,{recursive:true,errorOnExist:true,force:false});
  const exe=join(bin,'chrome-headless-shell.exe');
  const lib=join(hf,'node_modules/gsap/dist/gsap.min.js');
  const gsap=await readFile(lib,'utf8');
  if(createHash('sha256').update(gsap).digest('hex')!=='c174bfce53a729418d57a8ad8625e7247c793a22fef8e2851e3cfa3de9cd8280' ||
    await digest(exe)!=='addfa79abb060e1e514e155ed745d4bf96140bca402735958bb4e223aea0b98c')
    throw new LocalError('local.video_component_invalid');
  signal.throwIfAborted();
  const app=await chromium.launch({executablePath:exe,chromiumSandbox:true,headless:true,
    env:desktopEnvironment(cwd) as Record<string,string>,args:['--disable-background-networking']});
  const stop=()=>{void app.close().catch(()=>{});};
  signal.addEventListener('abort',stop,{once:true});
  try {
    signal.throwIfAborted();
    const context=await app.newContext({viewport:{width:1920,height:1080},serviceWorkers:'block',offline:true});
    await context.route('**/*',r=>r.abort());
    const page=await context.newPage();
    let failed=false;
    page.on('pageerror',()=>{failed=true;});
    const session=await context.newCDPSession(page);
    await page.setContent(screen);
    const duration=count/frameRate;
    const timeline:{name:string,start:number,end:number}[]=[];
    async function mount(name:string,parts:string[],start:number,end:number,host='paper',x=0,y=0,w=740,h=800,sx=1,sy=sx) {
      const html=component(source,name,gsap,parts,slides,captions,duration);
      await page.evaluate(data=>(globalThis as any).mount(data),{name,html,host,x,y,w,h,sx,sy});
      timeline.push({name,start,end});
    }
    await mount('caption-pill-karaoke',[],0,duration,'overlay',0,0,1920,1080);
    const freezeAt=Math.max(.08,Math.min((cards[1]?.at??2)-.46,duration/5,1.95));
    await mount('freeze-frame-dressing',[],freezeAt,freezeAt+.46,'face',0,0,1920,1080,1040/1920,800/1080);
    const covered=coveredPhrases(cards,captions,duration);
    let idx=-1;
    const seq=(prefix:string,i:number)=>join(cwd,prefix+String(i+1).padStart(5,'0')+'.jpg');
    for(let i=0;i<count;i++){
      signal.throwIfAborted();
      const t=i/frameRate;
      let next=Math.max(0,idx);
      while(cards[next+1] && cards[next+1]!.at<=t)next++;
      const card=cards[next]!, kind=card.kind,name=registryNames[kind];
      const start=next===0?0:card.at,end=cards[next+1]?.at??duration;
      if(next!==idx){
        idx=next;
        const parts=card.text.split('|').map(s=>s.trim());
        const title=kind==='metrics'?'评分看五项':kind==='stars'||(kind==='title'&&parts.length>1)?parts[0]:
          kind==='ring'||kind==='mark'?parts[1]:'';
        await page.evaluate(data=>(globalThis as any).change(data),{title:title||'',end:kind==='end'});
        if(kind==='grid'){
          await mount('number-pop-in',parts,start,end,'paper',0,36,740,245);
          await mount(name,parts,start,end,'paper',8,285,724,460);
        }else if(kind==='frame'){
          const labels=parts.length===2?parts:card.text.split(/和|与|、/u);
          if(labels.length===2 && labels.every(s=>s && s.length<=8)){
            // The template's document and product examples share one beat.
            for(const [i,label] of labels.entries())
              await mount(name,[label,i===0?'7':'4'],start,end,'paper',40,12+392*i,1920,1080,660/1920);
          }else await mount(name,parts,start,end,'paper',0,190,1920,1080,740/1920);
        }else if(kind==='end')await mount(name,parts,start,end,'overlay',0,-172,1920,1080);
        else if(name.startsWith('hw-')||kind==='morph')await mount(name,parts,start,end,'paper',0,kind==='title'?246:190,1920,1080,740/1920);
        else if(title)await mount(name,parts,start,end,'paper',0,179,740,600);
        else await mount(name,parts,start,end);
        if(kind==='split')await mount('transitions-push',parts,Math.max(start,end-.75),end,'overlay',0,0,1920,1080);
      }
      const progress=(t-start)/(end-start);
      const times:Record<string,number>={'caption-pill-karaoke':t};
      const freeze=t>=freezeAt && t<freezeAt+.46;
      if(freeze)times['freeze-frame-dressing']=.88+(t-freezeAt)*2;
      if(kind==='grid')times['number-pop-in']=.08+Math.min(1,progress*4);
      if(kind==='split' && t>end-.75)times['transitions-push']=4.41+(t-end+.75);
      const spans:Partial<Record<Card['kind'],number>>={title:4.4,grid:1.9,checks:3.8,ring:2.7,morph:2.2,replace:1.55,strike:1.9};
      times[name]=kind==='morph'?Math.max(0,(progress-.25)*2.6):kind==='checks'?.44+progress*3.55:.12+(spans[kind]??2.25)*progress;
      if(kind==='cloud')times[name]=.65+Math.min(1.9,progress*6);
      if(kind==='frame')times[name]=.3+Math.min(2.5,progress*5);
      if(kind==='end')times[name]=.6+progress;
      if(kind==='end' || covered.some(([a,b])=>t>=a && t<b))delete times['caption-pill-karaoke'];
      let picture='';
      if(!freeze || i===0){
        try{picture=await readFile(seq('face',i),'base64');}
        catch(e){if(i<count-3 || (e as NodeJS.ErrnoException).code!=='ENOENT')throw e;}
      }
      await page.evaluate(data=>(globalThis as any).draw(data),{times,picture,slide:-1100*Math.pow(Math.max(0,1-t/.42),3)});
      if(failed)throw new LocalError('local.paper_animation_failed');
      const {data}=await session.send('Page.captureScreenshot',{format:'jpeg',quality:91,optimizeForSpeed:true});
      await writeFile(seq('shot',i),data,'base64');
    }
    return timeline;
  } finally {
    signal.removeEventListener('abort',stop);
    await app.close();
  }
}
