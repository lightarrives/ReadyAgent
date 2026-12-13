import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'skill_example_artifact.dart';

/// 播放器需要带扩展名的本地文件；示例缓存以摘要命名，这里按摘要落一份可播放的副本。
/// 内容由 [bundle] 读取时校验，所以断网后看过的视频仍能播放。
class SkillVideoFile {
  static Future<({File page, Directory directory})> prepare(
      SkillTemplateVideo video, AssetBundle bundle,
      {required int background, String? cover, Directory? directory}) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(video.sha256)) {
      throw const FormatException('示例视频校验值无效');
    }
    directory ??= Directory(
        '${(await getApplicationSupportDirectory()).path}/community-resources/example-videos');
    await directory.create(recursive: true);
    final data = await bundle.load(video.asset);
    final media = File('${directory.path}/${video.sha256}.mp4');
    if (!await media.exists() || await media.length() != data.lengthInBytes) {
      await _write(media,
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    }
    final page = File('${directory.path}/${video.sha256}.html');
    final html = _page('${video.sha256}.mp4', await _poster(cover, bundle),
        (background & 0xffffff).toRadixString(16).padLeft(6, '0'));
    // 正在播放时不重写页面，Windows 上替换已打开的文件会失败。
    if (!await page.exists() || await page.readAsString() != html) {
      await _write(page, utf8.encode(html));
    }
    return (page: page, directory: directory);
  }

  /// 不少模板的第一帧接近空白，播放前先显示模板封面；封面读不到不影响播放。
  static Future<String> _poster(String? cover, AssetBundle bundle) async {
    if (cover == null) return '';
    try {
      final data = await bundle.load(cover);
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      return 'data:image/webp;base64,${base64Encode(bytes)}';
    } catch (_) {
      return '';
    }
  }

  static Future<void> _write(File file, List<int> bytes) async {
    final temp =
        File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.part');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  /// 系统自带的播放控件会把整个画面压暗，各平台样子也不一样，这里用一条统一的播放条。
  static String _page(String media, String poster, String background) => '''
<!doctype html><html lang="zh"><meta charset="utf-8"><style>
html,body{margin:0;height:100%;background:#$background;overflow:hidden;font:12px -apple-system,"Segoe UI",sans-serif;user-select:none}
body{display:flex;flex-direction:column}
#stage{flex:1;min-height:0;position:relative;cursor:pointer}
video{position:absolute;inset:0;margin:auto;width:100%;height:100%;object-fit:contain;border-radius:10px}
#bar{height:40px;color-scheme:dark;background:#$background;color:#fff;display:flex;align-items:center;gap:12px;padding:0 12px}
button{all:unset;cursor:pointer;display:grid;place-items:center;width:24px;height:24px;border-radius:4px}
button:focus-visible{outline:2px solid #fff}
svg{width:18px;height:18px;fill:#fff}
#seek{flex:1;min-width:0;height:4px;margin:0;-webkit-appearance:none;appearance:none;border-radius:2px;cursor:pointer;background:linear-gradient(to right,#508bff var(--p,0%),#777b82 var(--p,0%))}
#seek::-webkit-slider-thumb{-webkit-appearance:none;width:14px;height:14px;border-radius:50%;background:#fff}
#time{font-variant-numeric:tabular-nums;white-space:nowrap}
.playing .i-play,body:not(.playing) #play .i-pause,.muted .i-on,body:not(.muted) .i-off{display:none}
</style><body><div id="stage"><video src="$media${poster.isEmpty ? '#t=0.1' : ''}" poster="$poster" playsinline preload="auto" disablepictureinpicture></video>
</div>
<div id="bar"><button id="play" aria-label="播放或暂停"><svg class="i-play" viewBox="0 0 24 24"><path d="M8 5v14l11-7z"/></svg><svg class="i-pause" viewBox="0 0 24 24"><path d="M6 5h4v14H6zm8 0h4v14h-4z"/></svg></button>
<span id="time">0:00 / 0:00</span><input id="seek" type="range" min="0" max="1000" value="0" aria-label="播放进度">
<button id="mute" aria-label="静音"><svg class="i-on" viewBox="0 0 24 24"><path d="M3 9v6h4l5 5V4L7 9zm13.5 3a4.5 4.5 0 0 0-2.5-4v8a4.5 4.5 0 0 0 2.5-4zM14 3.2v2.1a7 7 0 0 1 0 13.4v2.1a9 9 0 0 0 0-17.6z"/></svg><svg class="i-off" viewBox="0 0 24 24"><path d="M3 9v6h4l5 5V4L7 9zm18.5.9-1.4-1.4L17.6 11l-2.5-2.5-1.4 1.4 2.5 2.5-2.5 2.5 1.4 1.4 2.5-2.5 2.5 2.5 1.4-1.4-2.5-2.5z"/></svg></button></div>
<script>
const v=document.querySelector('video'),b=document.body,seek=document.getElementById('seek'),time=document.getElementById('time');
const f=t=>{t=Math.floor(t||0);return Math.floor(t/60)+':'+String(t%60).padStart(2,'0')};
let started=false,drag=false;
const draw=()=>{const d=v.duration||0,t=started||drag?v.currentTime:0;if(!drag)seek.value=d?t/d*1000:0;seek.style.setProperty('--p',seek.value/10+'%');time.textContent=f(t)+' / '+f(d)};
const toggle=()=>{if(v.paused){if(!started){started=true;v.currentTime=0}v.play()}else v.pause()};
v.onplay=()=>{started=true;b.classList.add('playing')};v.onpause=()=>b.classList.remove('playing');
v.ontimeupdate=v.onseeked=draw;
v.onloadedmetadata=()=>{draw();const stage=v.parentElement;
  const resize=()=>{if(!v.videoWidth||!v.videoHeight)return;
    const scale=Math.min(stage.clientWidth/v.videoWidth,stage.clientHeight/v.videoHeight);
    v.style.width=v.videoWidth*scale+'px';v.style.height=v.videoHeight*scale+'px'};
  resize();window.onresize=resize};
v.onvolumechange=()=>b.classList.toggle('muted',v.muted);
document.getElementById('stage').onclick=document.getElementById('play').onclick=toggle;
document.getElementById('mute').onclick=()=>v.muted=!v.muted;
seek.oninput=()=>{drag=started=true;v.currentTime=seek.value/1000*(v.duration||0);draw()};seek.onchange=()=>{drag=false;draw()};
document.onkeydown=e=>{if(e.code==='Space'){e.preventDefault();toggle()}};
(function tick(){if(!v.paused)draw();requestAnimationFrame(tick)})();
</script></body></html>
''';
}
