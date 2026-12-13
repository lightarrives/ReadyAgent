import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../chat/widgets/file_preview/preview_webview_environment.dart';
import '../services/skill_example_artifact.dart';
import '../services/skill_video_file.dart';

/// 用系统网页组件播放一段已校验的本地示例视频，macOS 与 Windows 共用。
class SkillVideoPlayer extends StatefulWidget {
  // WKWebView 的透明底可能显示成白色，内嵌页、外框和全屏都使用同一套深色。
  static final palette = ColorScheme.fromSeed(
      seedColor: CupertinoColors.activeBlue, brightness: Brightness.dark);

  const SkillVideoPlayer(
      {super.key, required this.video, required this.cover, this.bundle});
  final SkillTemplateVideo video;
  final String cover;
  final AssetBundle? bundle;
  @override
  State<SkillVideoPlayer> createState() => _SkillVideoPlayerState();
}

class _SkillVideoPlayerState extends State<SkillVideoPlayer> {
  ({WebUri page, WebUri directory})? _source;
  WebViewEnvironment? _environment;
  String? _error;
  bool _shown = false;
  int _generation = 0;
  InAppWebViewController? _controller;

  /// 关弹窗、切版本或进全屏时，网页组件的原生视图可能比控件晚销毁，
  /// 声音会继续播。离开界面前先在页面里停掉视频并释放。
  void _stop() {
    final controller = _controller;
    _controller = null;
    if (controller == null) return;
    unawaited(controller
        .evaluateJavascript(
            source: "document.querySelectorAll('video').forEach(function(v){"
                "v.pause();v.removeAttribute('src');v.load();});")
        .catchError((_) => null));
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(SkillVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.video.sha256 != widget.video.sha256) {
      _stop();
      unawaited(_load());
    }
  }

  @override
  void deactivate() {
    _stop();
    super.deactivate();
  }

  @override
  void dispose() {
    _stop();
    _generation++;
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _source = null;
      _error = null;
      _shown = false;
    });
    try {
      final environment = await PreviewWebViewEnvironment.load();
      final file = await SkillVideoFile.prepare(
          widget.video, widget.bundle ?? rootBundle,
          cover: widget.cover,
          background: SkillVideoPlayer.palette.surfaceContainer.toARGB32());
      if (!mounted || generation != _generation) return;
      setState(() {
        _environment = environment;
        _source = (
          page: WebUri(file.page.uri.toString()),
          directory: WebUri(file.directory.uri.toString())
        );
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() => _error =
          error is StateError ? error.message.toString() : '视频加载失败，请重试或下载查看');
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    return Stack(fit: StackFit.expand, children: [
      if (!_shown)
        Image.asset(widget.cover,
            bundle: widget.bundle,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const SizedBox()),
      if (source != null)
        InAppWebView(
          key: ValueKey(_generation),
          webViewEnvironment: _environment,
          initialUrlRequest: URLRequest(url: source.page),
          initialSettings: InAppWebViewSettings(
              // 只允许读示例视频目录；脚本只用于本地播放页自己的播放条。
              allowingReadAccessTo: source.directory,
              javaScriptEnabled: true,
              javaScriptCanOpenWindowsAutomatically: false,
              transparentBackground: true,
              useShouldOverrideUrlLoading: true,
              supportMultipleWindows: false,
              disableContextMenu: true),
          shouldOverrideUrlLoading: (_, action) async =>
              action.request.url?.toString() == source.page.toString()
                  ? NavigationActionPolicy.ALLOW
                  : NavigationActionPolicy.CANCEL,
          onWebViewCreated: (controller) => _controller = controller,
          onLoadStop: (_, __) {
            if (mounted && !_shown) setState(() => _shown = true);
          },
        )
      else if (_error == null)
        const Center(child: CupertinoActivityIndicator(radius: 12)),
      if (_error != null)
        ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerLowest,
            child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: _load, child: const Text('重试')),
            ]))),
    ]);
  }
}
