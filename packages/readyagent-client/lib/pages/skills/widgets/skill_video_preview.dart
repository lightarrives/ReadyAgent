import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:readyagent_ui/readyagent_ui.dart';

import 'package:url_launcher/url_launcher.dart';

import 'skill_example_library.dart';
import '../services/skill_example_artifact.dart';
import 'skill_video_player.dart';

typedef SkillVideoBuilder = Widget Function(
    SkillTemplate template, SkillTemplateVideo video);

/// 全屏播放：标题、退出按钮和播放器；Esc 退出。
Future<void> showSkillVideoFullscreen(BuildContext context,
        {required String title, required WidgetBuilder player}) =>
    showDialog<void>(
        context: context,
        useSafeArea: false,
        builder: (ctx) => CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): () =>
                    Navigator.of(ctx).pop(),
              },
              child: Focus(
                autofocus: true,
                child: Dialog.fullscreen(
                  child: SafeArea(
                      child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(children: [
                      Row(children: [
                        // 让开 macOS 左上角的窗口按钮。
                        if (PlatformUtils.isMacOS) const SizedBox(width: 64),
                        Expanded(
                            child: Text(title,
                                style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600))),
                        TextButton.icon(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: const Icon(
                                CupertinoIcons.arrow_down_right_arrow_up_left,
                                size: 15),
                            label: const Text('退出全屏')),
                      ]),
                      const SizedBox(height: 8),
                      Expanded(
                          child: ColoredBox(
                              color: SkillVideoPlayer.palette.surfaceContainer,
                              child: player(ctx))),
                    ]),
                  )),
                ),
              ),
            ));

/// 模板与组件共用同一块预览区。高度由弹层分配，画面在剩余空间里等比缩放。
class SkillVideoPreview extends StatefulWidget {
  const SkillVideoPreview(
      {super.key,
      required this.artifact,
      required this.entry,
      this.videoBuilder,
      this.previewBuilder});
  final SkillExampleArtifact artifact;
  final SkillExampleEntry entry;
  final SkillVideoBuilder? videoBuilder;
  final Widget Function(String asset)? previewBuilder;

  @override
  State<SkillVideoPreview> createState() => _SkillVideoPreviewState();
}

class _SkillVideoPreviewState extends State<SkillVideoPreview> {
  String? _maker;
  bool _fullscreen = false;

  Widget _player(SkillTemplateVideo video) {
    final entry = widget.entry;
    final template = entry.template;
    final custom = template == null
        ? widget.previewBuilder?.call(video.asset)
        : widget.videoBuilder?.call(template, video);
    return custom ??
        SkillVideoPlayer(
            key: ValueKey(video.sha256),
            video: video,
            cover: template?.cover ?? entry.item?.poster ?? '',
            bundle: widget.artifact.bundle);
  }

  Future<void> _openFullscreen(SkillTemplateVideo video) async {
    // 全屏时卸载内嵌播放器，避免同时播放两份音频。
    setState(() => _fullscreen = true);
    await showSkillVideoFullscreen(context,
        title: [
          widget.entry.title,
          if (widget.entry.template != null) video.label
        ].join(' · '),
        player: (_) => _player(video));
    if (mounted) setState(() => _fullscreen = false);
  }

  Widget _header(SkillTemplateVideo? video, bool compact) {
    final entry = widget.entry;
    final item = entry.item;
    final source = item?.sourceUrl;
    final colors = Theme.of(context).colorScheme;
    final videos = entry.template?.videos ?? const <SkillTemplateVideo>[];
    return Row(children: [
      Expanded(
          child: Row(children: [
        Flexible(
            child: Tooltip(
                message: entry.title,
                child: Text(entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: compact ? 17 : 22,
                        fontWeight: FontWeight.w700)))),
        if (entry.badge != null) ...[
          const SizedBox(width: 8),
          Flexible(
              flex: 0,
              child: Container(
                  constraints: BoxConstraints(maxWidth: compact ? 76 : 128),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(6)),
                  child: Text(entry.badge!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurfaceVariant)))),
        ],
      ])),
      if (source != null)
        TextButton(
            onPressed: () => launchUrl(Uri.parse(source),
                mode: LaunchMode.externalApplication),
            style: TextButton.styleFrom(
                foregroundColor: colors.onSurfaceVariant,
                minimumSize: const Size(32, 32),
                padding: const EdgeInsets.symmetric(horizontal: 6)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (!compact || videos.length < 2) ...[
                const Text('查看来源'),
                const SizedBox(width: 6)
              ],
              const Icon(CupertinoIcons.arrow_up_right,
                  size: 16, semanticLabel: '查看来源'),
            ])),
      if (videos.length > 1 && video != null) ...[
        const SizedBox(width: 8),
        SizedBox(
            width: compact ? 196 : 254,
            child: UiSegmentedTabs<String>(
                groupId: 'skill-video-maker',
                height: compact ? 32 : 38,
                expand: true,
                fontSize: compact ? 12 : 14,
                segmentPadding: EdgeInsets.zero,
                activeColor: colors.primary,
                inactiveColor: colors.onSurfaceVariant,
                trackColor: colors.surfaceContainerLow,
                pillColor: colors.surface,
                tabs: [
                  for (final v in videos)
                    UiSegmentedTab(value: v.maker, label: v.label)
                ],
                current: video.maker,
                onChanged: (maker) => setState(() => _maker = maker))),
      ] else if (videos.length == 1 && source == null)
        Text(videos.single.label,
            style: TextStyle(color: colors.onSurfaceVariant)),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final item = entry.item;
    final videos = entry.template?.videos;
    final video = videos?.where((v) => v.maker == _maker).firstOrNull ??
        videos?.firstOrNull ??
        item?.video;
    final details = [
      if (item?.note != null) item!.note!,
      if (item != null && item.description.isNotEmpty) item.description,
      if (entry.component && item != null) '${item.group} · ${item.type}',
    ];
    final colors = Theme.of(context).colorScheme;
    final dark = SkillVideoPlayer.palette;
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < 580 || box.maxHeight < 290;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _header(video, compact),
        if (details.isNotEmpty && box.maxHeight > 150)
          Tooltip(
              message: details.join('\n'),
              child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(details.join('  ·  '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13, color: colors.onSurfaceVariant)))),
        SizedBox(height: compact ? 8 : 14),
        Expanded(
            child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                    color: dark.surfaceContainer,
                    borderRadius: BorderRadius.circular(12)),
                child: video == null
                    ? SkillExampleCover(
                        entry: entry,
                        bundle: widget.artifact.bundle,
                        fit: BoxFit.contain)
                    : Stack(fit: StackFit.expand, children: [
                        // 原生 WebView 不覆盖全屏按钮；播放条占底部 40px。
                        if (!_fullscreen)
                          Padding(
                              padding: EdgeInsets.fromLTRB(
                                  44, compact ? 8 : 18, 44, 2),
                              child: _player(video)),
                        Positioned(
                            right: 4,
                            bottom: 2,
                            child: UiIconButton(
                                icon: CupertinoIcons
                                    .arrow_up_left_arrow_down_right,
                                size: 40,
                                iconSize: 19,
                                tooltip: '全屏',
                                color: dark.onSurface,
                                onTap: () => _openFullscreen(video))),
                      ]))),
      ]);
    });
  }
}
