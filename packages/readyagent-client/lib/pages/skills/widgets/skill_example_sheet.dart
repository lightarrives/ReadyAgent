import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:readyagent_ui/readyagent_ui.dart';
import '../models/skill_models.dart';
import '../services/skill_example_artifact.dart';
import 'skill_artifact_preview.dart';
import 'skill_gallery_theme.dart';
import 'skill_icon.dart';

import 'skill_example_library.dart';
import 'skill_video_preview.dart';

/// A finished example and its exact prompt. Filling a draft never sends it.
class SkillExampleSheet extends StatefulWidget {
  const SkillExampleSheet(
      {super.key,
      required this.skill,
      required this.onClose,
      required this.onFill,
      this.hasDraft = false,
      this.artifact,
      this.videoBuilder,
      this.previewBuilder,
      this.desktopOnlyNote,
      this.onUseInCodex,
      this.onUseInClaudeCode});
  final Skill skill;
  final VoidCallback onClose;

  /// [prompt] 是当前展示的提示词；视频示例随所选模板变化。
  final Future<void> Function(bool replace, String prompt) onFill;
  final bool hasDraft;
  final SkillExampleArtifact? artifact;
  final SkillVideoBuilder? videoBuilder;

  /// 测试环境没有系统网页组件，用它替换官方预览视频的播放器。
  final Widget Function(String url)? previewBuilder;

  /// 只能在桌面端助手里用的技能：不提供「用这套模板」，改为打开 Codex／Claude Code，
  /// 并把当前选中条目的提示词交过去。
  final String? desktopOnlyNote;
  final Future<void> Function(String prompt)? onUseInCodex;
  final Future<void> Function(String prompt)? onUseInClaudeCode;
  @override
  State<SkillExampleSheet> createState() => _SkillExampleSheetState();
}

class _SkillExampleSheetState extends State<SkillExampleSheet> {
  final _scroll = ScrollController();
  final _fillMenuKey = GlobalKey<PopupMenuButtonState<bool>>();
  bool _busy = false;
  bool _copied = false;
  bool _expanded = false;
  bool _filterOpen = false;
  String? _error;

  /// 视频示例分「模板」「组件库」两页，各自记住选中的条目。
  late List<SkillExampleEntry> _templates;
  late List<SkillExampleEntry> _components;
  bool _componentPage = false;
  final _selected = <bool, String>{};
  String? _group;
  final _search = TextEditingController();

  bool get _video => widget.artifact?.isVideo ?? false;
  List<SkillExampleEntry> get _pageEntries =>
      _componentPage ? _components : _templates;
  List<SkillExampleEntry> get _visible {
    final query = _search.text.trim().toLowerCase();
    return [
      for (final e in _pageEntries)
        if ((_group == null || e.item?.group == _group) &&
            (query.isEmpty || e.searchText.contains(query)))
          e
    ];
  }

  SkillExampleEntry? get _entry {
    if (!_video) return null;
    final key = _selected[_componentPage];
    return _pageEntries.where((e) => e.key == key).firstOrNull ??
        _pageEntries.firstOrNull;
  }

  String get _prompt =>
      _entry?.prompt ?? widget.artifact?.prompt ?? widget.skill.usageExample;

  @override
  void initState() {
    super.initState();
    _entries();
  }

  @override
  void didUpdateWidget(SkillExampleSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artifact != widget.artifact) _entries();
  }

  void _entries() {
    final artifact = widget.artifact;
    _templates = artifact == null || !artifact.isVideo
        ? const []
        : SkillExampleEntry.templates(artifact);
    _components = artifact == null || !artifact.isVideo
        ? const []
        : SkillExampleEntry.components(artifact);
  }

  void _select(SkillExampleEntry entry) {
    if (_busy || entry.key == _entry?.key) return;
    setState(() {
      _selected[_componentPage] = entry.key;
      _copied = false;
      _expanded = false;
      _error = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _switchPage(bool component) {
    if (_busy || component == _componentPage) return;
    setState(() {
      _componentPage = component;
      _filterOpen = false;
      _group = null;
      _search.clear();
      _copied = false;
      _expanded = false;
      _error = null;
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _fill(bool replace) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onFill(replace, _prompt);
    } catch (e) {
      if (mounted) {
        setState(() =>
            _error = e is StateError ? e.message.toString() : '技能准备失败，请重试');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handoff(Future<void> Function(String prompt) run) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await run(_prompt);
    } catch (e) {
      if (mounted) {
        setState(() =>
            _error = e is StateError ? e.message.toString() : '打开客户端失败，请重试');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _desktopActions(ButtonStyle style) {
    final codex = widget.onUseInCodex;
    final claude = widget.onUseInClaudeCode;
    final buttons = [
      if (codex != null)
        FilledButton(
            style: style,
            onPressed: _busy ? null : () => _handoff(codex),
            child: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('在 Codex 中使用', maxLines: 1))),
      if (claude != null)
        FilledButton(
            style: style,
            onPressed: _busy ? null : () => _handoff(claude),
            child: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('在 Claude Code 中使用', maxLines: 1))),
    ];
    if (buttons.isEmpty) return const SizedBox.shrink();
    return Row(children: [
      for (var i = 0; i < buttons.length; i++) ...[
        if (i > 0) const SizedBox(width: 12),
        Expanded(child: buttons[i]),
      ]
    ]);
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: _prompt));
      if (mounted) setState(() => _copied = true);
    } catch (_) {
      if (mounted) setState(() => _error = '复制失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) => Theme(
        data: skillGalleryTheme(Theme.of(context)),
        child: DefaultTextStyle.merge(
            style: skillGalleryTextStyle,
            child: Builder(builder: _buildContent)),
      );

  Widget _actions(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final video = _video;
    final fillLabel = !video ? '填入对话' : (_componentPage ? '使用这个组件' : '用这套模板');
    final style = FilledButton.styleFrom(
        minimumSize: Size(116, video ? 48 : 40),
        // 桌面默认紧凑密度会把按钮压回 40，视频示例按设计图保持 48。
        visualDensity: video ? VisualDensity.standard : null,
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
        textStyle: skillGalleryTextStyle.copyWith(
            fontSize: video ? 16 : 14,
            fontWeight: video ? FontWeight.w600 : FontWeight.w500),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)));
    if (widget.desktopOnlyNote != null) return _desktopActions(style);
    if (widget.hasDraft) {
      return PopupMenuButton<bool>(
        key: _fillMenuKey,
        enabled: !_busy,
        tooltip: '选择填入方式',
        onSelected: _fill,
        itemBuilder: (_) => const [
          PopupMenuItem(value: false, child: Text('追加到草稿')),
          PopupMenuItem(value: true, child: Text('替换草稿'))
        ],
        child: FilledButton(
            style: style,
            onPressed: _busy
                ? null
                : () => _fillMenuKey.currentState?.showButtonMenu(),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Expanded(
                  child: Text(_busy ? '准备中…' : fillLabel,
                      textAlign: TextAlign.center)),
              const Icon(CupertinoIcons.chevron_down, size: 14)
            ])),
      );
    }
    return FilledButton.icon(
        iconAlignment: video ? IconAlignment.end : IconAlignment.start,
        style: style,
        onPressed: _busy ? null : () => _fill(false),
        icon: _busy
            ? const CupertinoActivityIndicator(radius: 7)
            : const Icon(CupertinoIcons.arrow_right, size: 15),
        label: Text(_busy ? '准备中…' : fillLabel));
  }

  Widget _copyButton(BuildContext context) => TextButton.icon(
      style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.onSurface),
      onPressed: _copy,
      icon: const Icon(CupertinoIcons.doc_on_doc, size: 15),
      label: Text(_copied
          ? '已复制'
          : _video
              ? '复制'
              : '复制示例'));

  Widget _promptText(BuildContext context) => Scrollbar(
      controller: _scroll,
      thumbVisibility: true,
      child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.only(right: 12, bottom: 16),
          child: SelectableText(_prompt,
              style: TextStyle(
                  fontSize: 15,
                  height: 1.65,
                  color: Theme.of(context).colorScheme.onSurface))));

  Widget _hint(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = _error ??
        widget.desktopOnlyNote ??
        (_video ? '填入后可编辑，不会自动发送' : '填入后可继续修改，不会自动发送。');
    return Tooltip(
        message: text,
        child: Text(text,
            maxLines: _video ? 3 : null,
            overflow: _video ? TextOverflow.ellipsis : null,
            style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color:
                    _error == null ? colors.onSurfaceVariant : colors.error)));
  }

  Widget _preview(SkillExampleArtifact artifact) =>
      SkillArtifactPreview(artifact: artifact);

  Widget _promptPane(BuildContext context) => Padding(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(CupertinoIcons.text_quote, size: 19),
          const SizedBox(width: 8),
          const Text('对应提示词',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          const Spacer(),
          _copyButton(context),
        ]),
        const SizedBox(height: 8),
        Expanded(child: _promptText(context)),
        const Divider(height: 24),
        _hint(context),
        const SizedBox(height: 12),
        _actions(context),
      ]));

  Widget _videoHeader(
      BuildContext context, Skill skill, SkillExampleArtifact artifact) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, box) {
      final narrow = box.maxWidth < 640;
      final tabs = UiUnderlineTabs<bool>(
          horizontalPadding: narrow ? 0 : 20,
          topPadding: 0,
          showBottomBorder: false,
          activeColor: colors.primary,
          inactiveColor: colors.onSurfaceVariant,
          indicatorWidth: 42,
          tabs: [
            UiUnderlineTab(value: false, label: '模板 ${_templates.length}'),
            if (_components.isNotEmpty)
              UiUnderlineTab(value: true, label: '组件库 ${_components.length}'),
          ],
          current: _componentPage,
          onChanged: _switchPage);
      return Padding(
          padding: EdgeInsets.symmetric(
              horizontal: narrow ? 12 : 24, vertical: narrow ? 5 : 14),
          child: Row(children: [
            Expanded(
                child: Row(children: [
              if (!narrow) ...[
                Flexible(
                    child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: IntrinsicWidth(
                            child: UiSheetHeader(
                                title: skill.displayTitle,
                                leading:
                                    SkillIcon(iconUrl: skill.iconUrl, size: 42),
                                trailing: Padding(
                                    padding: const EdgeInsets.only(left: 16),
                                    child: Text(artifact.title,
                                        style: TextStyle(
                                            fontSize: 15,
                                            color:
                                                colors.onSurfaceVariant))))))),
                const SizedBox(width: 22),
                const SizedBox(height: 26, child: VerticalDivider(width: 1)),
              ],
              if (narrow) ...[
                SkillIcon(iconUrl: skill.iconUrl, size: 30),
                const SizedBox(width: 12),
              ],
              if (narrow)
                Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: tabs))
              else
                tabs,
            ])),
            UiIconButton(
                icon: CupertinoIcons.xmark,
                tooltip: '关闭',
                color: colors.onSurfaceVariant,
                enabled: !_busy,
                onTap: widget.onClose),
          ]));
    });
  }

  Widget _browser(
      BuildContext context, SkillExampleArtifact artifact, bool horizontal) {
    final colors = Theme.of(context).colorScheme;
    final library = artifact.library;
    final groups = library == null || library.isComponents != _componentPage
        ? const <({String name, int count})>[]
        : library.groups;
    final filter = _filterOpen && groups.length > 1;
    return ColoredBox(
        color: Color.alphaBlend(
            colors.surfaceContainerLow.withValues(alpha: .65), colors.surface),
        child: Column(children: [
          if (_componentPage || groups.length > 1 || _templates.length > 6)
            Padding(
                padding: EdgeInsets.fromLTRB(14, horizontal ? 6 : 16, 14, 0),
                child: UiSearchField(
                    key: ValueKey('search-$_componentPage'),
                    height: 38,
                    fillColor: colors.surface,
                    hintText: !_componentPage
                        ? '搜索模板'
                        : !horizontal && MediaQuery.sizeOf(context).width < 1050
                            ? '搜索组件'
                            : '搜索组件名、编号或用途',
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    trailing: groups.length < 2
                        ? null
                        : UiIconButton(
                            icon: CupertinoIcons.slider_horizontal_3,
                            tooltip: _group == null ? '筛选分类' : '清除分类筛选',
                            color: filter
                                ? colors.primary
                                : colors.onSurfaceVariant,
                            onTap: () => setState(() {
                                  _filterOpen = !_filterOpen;
                                  if (!_filterOpen) _group = null;
                                })))),
          if (filter)
            Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                child: UiSelect<String>(
                    height: 34,
                    value: _group ?? '',
                    options: [
                      UiSelectOption(
                          value: '', label: '全部 ${_pageEntries.length}'),
                      for (final g in groups)
                        UiSelectOption(
                            value: g.name, label: '${g.name} ${g.count}')
                    ],
                    onChanged: (g) => setState(() {
                          _group = g == '' ? null : g;
                          _filterOpen = _group != null;
                        }))),
          if (horizontal) const SizedBox(height: 6),
          Expanded(
              child: SkillExampleList(
                  key: ValueKey(
                      (_componentPage, _group, _search.text, horizontal)),
                  entries: _visible,
                  selected: _entry?.key,
                  horizontal: horizontal,
                  bundle: artifact.bundle,
                  onSelected: _select)),
          if (horizontal) const SizedBox(height: 6),
        ]));
  }

  Widget _videoPrompt(BuildContext context, bool compact) {
    final colors = Theme.of(context).colorScheme;
    return Container(
        padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 18, vertical: compact ? 4 : 8),
        decoration: BoxDecoration(
            color: colors.surfaceContainerLow.withValues(alpha: .7),
            borderRadius: BorderRadius.circular(10)),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(CupertinoIcons.list_bullet,
                    size: 18, color: colors.primary),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(_componentPage ? '组件提示词' : '模板提示词',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600))),
                TextButton.icon(
                    iconAlignment: IconAlignment.end,
                    icon: Icon(
                        _expanded
                            ? CupertinoIcons.chevron_up
                            : CupertinoIcons.chevron_down,
                        size: 13),
                    onPressed: () => setState(() => _expanded = !_expanded),
                    label: Text(_expanded ? '收起' : '展开')),
                _copyButton(context),
              ]),
              if (_expanded)
                Expanded(child: _promptText(context))
              else
                Text(_prompt.replaceAll(RegExp(r'\s+'), ' ').trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 14,
                        height: 1.5,
                        color: colors.onSurfaceVariant)),
            ]));
  }

  // 操作栏不在列表或提示词的滚动区内。桌面专用技能保留两个外部入口。
  Widget _footer(BuildContext context, bool compact) {
    final desktop = widget.desktopOnlyNote != null;
    return Padding(
        padding: EdgeInsets.symmetric(
            horizontal: compact ? 14 : 26, vertical: compact ? 8 : 16),
        child: LayoutBuilder(builder: (context, box) {
          final stacked = box.maxWidth < (desktop ? 640 : 400);
          final actions = SizedBox(
              width: stacked && desktop
                  ? box.maxWidth
                  : desktop
                      ? 368
                      : compact
                          ? 166
                          : 218,
              child: _actions(context));
          if (stacked) {
            return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Align(alignment: Alignment.centerLeft, child: _hint(context)),
                  const SizedBox(height: 4),
                  actions
                ]);
          }
          return Row(children: [
            Expanded(child: _hint(context)),
            const SizedBox(width: 14),
            actions
          ]);
        }));
  }

  Widget _detail(BuildContext context, SkillExampleArtifact artifact) {
    final entry = _entry;
    if (entry == null) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxHeight < 600 || box.maxWidth < 620;
      final gap = compact ? 10.0 : 18.0;
      final inset = compact ? 14.0 : 26.0;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
            child: Padding(
                padding: EdgeInsets.symmetric(horizontal: inset, vertical: gap),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                          child: SkillVideoPreview(
                              artifact: artifact,
                              entry: entry,
                              videoBuilder: widget.videoBuilder,
                              previewBuilder: widget.previewBuilder)),
                      SizedBox(height: gap),
                      SizedBox(
                          height: _expanded
                              ? (box.maxHeight * .35).clamp(100.0, 270.0)
                              : null,
                          child: _videoPrompt(context, compact)),
                    ]))),
        const Divider(height: 1),
        _footer(context, compact),
      ]);
    });
  }

  Widget _videoBody(BuildContext context, SkillExampleArtifact artifact) =>
      LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 640) {
          final search = _componentPage ||
              _templates.length > 6 ||
              (artifact.library?.isComponents == false &&
                  artifact.library!.groups.length > 1);
          return Column(children: [
            SizedBox(
                height: 118 + (search ? 44 : 0) + (_filterOpen ? 40 : 0),
                child: _browser(context, artifact, true)),
            Expanded(child: _detail(context, artifact)),
          ]);
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
              width: (box.maxWidth * .28).clamp(212.0, 360.0),
              child: _browser(context, artifact, false)),
          Expanded(child: _detail(context, artifact)),
        ]);
      });

  Widget _buildContent(BuildContext context) {
    final s = widget.skill;
    final artifact = widget.artifact;
    final video = _video;
    final colors = Theme.of(context).colorScheme;
    return PopScope(
        canPop: !_busy,
        child: Material(
            color: colors.surface,
            child: SafeArea(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  if (video)
                    _videoHeader(context, s, artifact!)
                  else
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 18),
                        color: colors.surfaceContainerLowest,
                        child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SkillIcon(iconUrl: s.iconUrl, size: 42),
                              const SizedBox(width: 12),
                              Expanded(
                                  child: UiSheetHeader(
                                      title: artifact == null
                                          ? '使用示例'
                                          : s.displayTitle,
                                      subtitle:
                                          artifact?.title ?? s.displayTitle,
                                      onClose: widget.onClose,
                                      closeEnabled: !_busy)),
                            ])),
                  const Divider(height: 1),
                  Expanded(
                      child: video
                          ? _videoBody(context, artifact!)
                          : artifact == null
                              ? _promptPane(context)
                              : LayoutBuilder(builder: (context, box) {
                                  if (box.maxWidth >= 800) {
                                    return Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Expanded(
                                              flex: 63,
                                              child: _preview(artifact)),
                                          VerticalDivider(
                                              width: 1,
                                              thickness: 1,
                                              color: colors.outlineVariant),
                                          Expanded(
                                              flex: 37,
                                              child: _promptPane(context)),
                                        ]);
                                  }
                                  return DefaultTabController(
                                      length: 2,
                                      child: Column(children: [
                                        TabBar(tabs: [
                                          const Tab(text: '成品预览'),
                                          const Tab(text: '对应提示词')
                                        ]),
                                        Expanded(
                                            child: TabBarView(children: [
                                          _preview(artifact),
                                          _promptPane(context)
                                        ])),
                                      ]));
                                })),
                ]))));
  }
}
