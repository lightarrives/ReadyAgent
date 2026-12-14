import { mkdtemp, open, rename, rm, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { pipeline } from 'node:stream/promises';
import { z } from 'zod';
import { validateRelativePath } from './artifacts.js';
import type { DesktopTool } from './broker.js';
import { openSelected } from './community-attachments.js';
import { confineWindows } from './confinement.js';
import { declareDeliverables, existingDeliveryIssues } from './deliverables.js';
import { LocalError } from './ledger.js';
import { videoEncoder } from './optional-runtime.js';
import { desktopEnvironment } from './platform.js';
import { runOwnedCommand } from './process.js';
import { publishSerially, type LocalToolOptions } from './tools.js';

const supported = /\.(mp4|mov|m4v)$/i;
export function videoGuide(files: { name: string }[]): string {
  return process.platform === 'win32' && process.arch === 'x64' && files.some(f => supported.test(f.name))
    ? 'Windows 口播剪辑：先看用户要求和已选技能说明。原声裁剪、定稿字幕、底部黑胶囊字幕优先直接调用 render_caption_video，传本轮视频附件编号。此工具直接渲染、登记并交付 MP4，不再 publish_artifact，不需要安装 npm、浏览器或运行脚本。没有精确时间码时 captions 只填 text，让工具按停顿和字数估算时间并在回复中说明。不要编造转写。若明确要求指定组件、复杂动效或整套模板，不可用基础字幕冒充，告知需在外部桌面端使用对应技能。'
    : '';
}

const schema = z.object({
  id: z.number().int().positive(),
  name: z.string().max(160).regex(/^[^<>:"/\\|?*\x00-\x1f]+\.mp4$/i),
  start: z.number().nonnegative().optional(),
  duration: z.number().positive().max(300).optional(),
  captions: z.array(z.object({
    text: z.string().trim().min(1).max(24).regex(/^[^{}\\\x00-\x1f\u2028\u2029]+$/u),
    start: z.number().min(0).max(300).optional(),
    end: z.number().positive().max(300).optional(),
  }).strict()).max(300),
}).strict();
type Clip = z.infer<typeof schema>;

function time(seconds: number) {
  const cs = Math.round(seconds * 100);
  const two = (v: number) => String(v).padStart(2, '0');
  return '0:' + two(Math.floor(cs / 6000)) + ':' + two(Math.floor(cs / 100) % 60) + '.' + two(cs % 100);
}

function elapsed(stdout: string) {
  const seconds = Number([...stdout.matchAll(/out_time_us=(\d+)/g)].at(-1)?.[1]) / 1e6;
  if (!stdout.includes('progress=end') || !(seconds > 0)) throw new LocalError('local.video_encoding_failed');
  if (seconds > 300.1) throw new LocalError('local.video_limit');
  return seconds;
}

// Snap proportional cue boundaries to nearby pauses without skipping a cue.
// This only aligns user-supplied text, it does not transcribe speech.
function align(cues: Clip['captions'], seconds: number, log: string) {
  const gaps = [...log.matchAll(/\] silence_end: ([\d.]+) \| silence_duration: ([\d.]+)/g)]
    .map(m => Number(m[1]) - Number(m[2]) / 2);
  const total = cues.reduce((n, c) => n + c.text.length, 0);
  let count = 0;
  let end = 0;
  return cues.map(({ text }) => {
    const start = end;
    count += text.length;
    const target = seconds * count / total;
    const tolerance = Math.min(1.5, (target - start) * 0.5, (seconds - target) * 0.5);
    end = gaps.reduce((best, gap) => Math.abs(gap - target) < Math.min(tolerance, Math.abs(best - target)) ? gap : best, Infinity);
    if (!Number.isFinite(end)) end = target;
    return { text, start, end };
  });
}

// Render text and the vector pill separately. ASS control characters are
// excluded by the schema. No text or user filename is part of the filter.
function subtitles(captions: Required<Clip['captions'][number]>[]) {
  const lines = [
    '[Script Info]', 'ScriptType: v4.00+', 'PlayResX: 1920', 'PlayResY: 1080', 'WrapStyle: 2',
    '[V4+ Styles]',
    'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding',
    'Style: Default,Microsoft YaHei,68,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,1,0,0,0,100,100,0,0,1,0,0,5,0,0,0,1',
    '[Events]', 'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text',
  ];
  let previous = 0;
  for (const { text, start, end } of captions) {
    if (start < previous || time(start) === time(end) || end <= start) throw new LocalError('local.video_timing');
    previous = end;
    const stamp = ',' + time(start) + ',' + time(end) + ',Default,,0,0,0,,';
    const w = Array.from(text).reduce((width, c) => width + (/^[a-z0-9 ]$/i.test(c) ? 47 : 68), 96);
    const path = 'm 54 0 l ' + (w-54) + ' 0 b ' + (w-24) + ' 0 ' + w + ' 24 ' + w + ' 54 ' +
      'b ' + w + ' 84 ' + (w-24) + ' 108 ' + (w-54) + ' 108 l 54 108 b 24 108 0 84 0 54 b 0 24 24 0 54 0';
    lines.push('Dialogue: 0' + stamp + '{\\pos(960,934)\\1c&H000000&\\1a&H20&\\p1}' + path,
      'Dialogue: 1' + stamp + '{\\pos(960,934)}' + text);
  }
  return lines.join('\n') + '\n';
}

export function captionVideoTool(opts: LocalToolOptions): DesktopTool {
  return {
    name: 'render_caption_video', operation: 'write', schema, inputSchema: z.toJSONSchema(schema),
    description: 'Windows 本地裁剪本轮 MP4/MOV/M4V 口播附件并烧录底部黑胶囊字幕，保留原声，自动交付 1080p MP4。id 为附件编号，name 为成品文件名。可选 start、duration 为原片起点和截取秒数，默认整片。captions 的 start/end 为成片相对秒数，按顺序不重叠，每句最多24字。无时间码时所有句子仅传 text，工具按音频停顿和字数估算。仅裁剪可传空数组。成片最长5分钟、低于128 MiB。无自动语音识别或模板动画。',
    async call(run, args, signal) {
      const clip = schema.parse(args);
      validateRelativePath(clip.name);
      const file = run.config.attachments?.[clip.id - 1];
      if (!file || !supported.test(file.name)) throw new LocalError('local.invalid_attachment');
      const estimated = clip.captions.length > 0 && clip.captions.every(c => c.start === undefined && c.end === undefined);
      const timed = estimated ? [] : clip.captions.map(({ text, start, end }) => {
        if (start === undefined || end === undefined) throw new LocalError('local.video_timing');
        return { text, start, end };
      });
      const binary = await videoEncoder(signal);
      // Never grant the encoder access to the employee workspace, dependency
      // trees, original media path or the parent directory of private state.
      const scratch = await mkdtemp(join(opts.privateRoot, 'clip-'));
      try {
        const fd = await openSelected(file);
        try {
          if (!file.size) throw new LocalError('local.invalid_attachment');
          const out = await open(join(scratch, 'input.mov'), 'wx', 0o600);
          try {
            await pipeline(fd.createReadStream({ end: file.size - 1 }), out.createWriteStream(), { signal });
          } finally { await out.close(); }
        } finally { await fd.close(); }
        await (await openSelected(file)).close();
        const limits = { cpuSeconds: 900, maxRssMb: 2048, maxProcesses: 4, intervalMs: 1000 };
        const encode = async (output: string[], level = 'error') => {
          const argv = confineWindows([binary, '-nostdin', '-v', level, '-xerror', '-progress', 'pipe:1', '-nostats',
            '-protocol_whitelist', 'file', '-f', 'mov', '-threads', '3', ...(clip.start ? ['-ss', String(clip.start)] : []),
            '-i', 'input.mov', '-t', String(clip.duration ?? 301), ...output],
            { readOnly: [binary], readWrite: [scratch], brokerPort: opts.brokerPort, windowsStandaloneShell: true, limits });
          const result = await runOwnedCommand(argv, { cwd: scratch, env: desktopEnvironment(scratch), signal, limits, timeoutMs: 300_000 });
          if (result.code) throw new LocalError('local.video_encoding_failed');
          return { seconds: elapsed(result.stdout), log: result.stderr };
        };
        if (estimated) {
          const audio = await encode(['-map', '0:a:0', '-af', 'silencedetect=noise=-36dB:d=0.22', '-f', 'null', '-'], 'info');
          timed.push(...align(clip.captions, audio.seconds, audio.log));
        }
        await writeFile(join(scratch, 'captions.ass'), subtitles(timed), { flag: 'wx' });
        const filters = ["scale=w='trunc(min(1920,1080*dar)/2)*2':h='trunc(min(1080,1920/dar)/2)*2'", 'setsar=1',
          'pad=1920:1080:(ow-iw)/2:(oh-ih)/2', ...(clip.captions.length ? ['ass=captions.ass'] : [])];
        const { seconds } = await encode(['-map', '0:v:0', '-map', '0:a:0', '-map_metadata', '-1', '-map_chapters', '-1',
          '-fs', '134217728', '-vf', filters.join(','), '-c:v', 'libx264',
          '-preset', 'veryfast', '-threads', '4', '-pix_fmt', 'yuv420p', '-crf', '21', '-c:a', 'aac', '-b:a', '160k',
          '-movflags', '+faststart', '-abort_on', 'empty_output_stream', 'render.mp4']);
        if ((await stat(join(scratch, 'render.mp4'))).size >= 127 * 1024 * 1024) throw new LocalError('local.video_limit');
        if ((timed.at(-1)?.end ?? 0) > seconds + 0.1) throw new LocalError('local.video_timing');
        await rename(join(scratch, 'render.mp4'), join(scratch, clip.name));
        return await publishSerially(run, async () => {
          signal.throwIfAborted();
          const mime = 'video/mp4';
          const { tenant, account, device, employee, conversation } = run.task;
          const artifact = await opts.artifacts.publish({ tenant, account, device, employee, conversation, run: run.task.run }, scratch, clip.name, mime);
          declareDeliverables(run, [...(run.deliverables ?? []), { name: clip.name, mime, min_bytes: 1, text_contains: [] }]);
          run.artifacts.push(artifact);
          run.artifactsChanged?.();
          const delivery_issues = await existingDeliveryIssues(run, opts.artifacts, { name: clip.name, path: clip.name });
          return { artifact, seconds, estimated, captions: clip.captions.length, delivery_issues };
        });
      } finally { await rm(scratch, { recursive: true, force: true, maxRetries: 3 }); }
    },
    isError: result => (result as { delivery_issues: unknown[] }).delivery_issues.length > 0,
  };
}
