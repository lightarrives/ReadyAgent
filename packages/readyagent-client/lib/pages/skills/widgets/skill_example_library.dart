import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../services/skill_example_artifact.dart';

/// 弹层里的一张卡：我们做过示例的模板，或官方的一个模板、组件。
class SkillExampleEntry {
  const SkillExampleEntry({this.template, this.item, required this.component})
      : assert(template != null || item != null);
  final SkillTemplate? template;
  final SkillLibraryItem? item;

  /// 组件只管一处效果，按钮是「使用这个组件」。
  final bool component;
  String get key => item?.id ?? template!.code;
  String get title => item?.title ?? template!.name;
  String get prompt => template?.prompt ?? item!.prompt;
  String? get badge => component ? item?.id : null;
  String get searchText => [
        item?.id,
        title,
        item?.group,
        item?.type,
        item?.description
      ].whereType<String>().join(' ').toLowerCase();

  /// 模板页：技能自带的全部模板；组件库技能只有我们拼的模板。
  static List<SkillExampleEntry> templates(SkillExampleArtifact artifact) {
    final library = artifact.library;
    if (library == null || library.isComponents) {
      return [
        for (final t in artifact.templates)
          SkillExampleEntry(template: t, component: false)
      ];
    }
    final byCode = {for (final t in artifact.templates) t.code: t};
    return [
      for (final item in library.items)
        SkillExampleEntry(
            item: item, template: byCode[item.template], component: false)
    ];
  }

  static List<SkillExampleEntry> components(SkillExampleArtifact artifact) {
    final library = artifact.library;
    if (library == null || !library.isComponents) return const [];
    return [
      for (final item in library.items)
        SkillExampleEntry(item: item, component: true)
    ];
  }
}

/// 卡片和右栏共用的封面：我们的模板读示例包，官方条目读官方预览图。
class SkillExampleCover extends StatelessWidget {
  const SkillExampleCover(
      {super.key, required this.entry, this.bundle, this.fit = BoxFit.cover});
  final SkillExampleEntry entry;
  final AssetBundle? bundle;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
        color: colors.surfaceContainerHigh,
        child: Center(
            child: Text(entry.component ? '暂无官方预览' : '示例视频制作中',
                style:
                    TextStyle(fontSize: 13, color: colors.onSurfaceVariant))));
    final template = entry.template;
    if (template != null) {
      return Image.asset(template.cover,
          bundle: bundle, fit: fit, errorBuilder: (_, __, ___) => placeholder);
    }
    final poster = entry.item?.poster;
    if (poster == null) return placeholder;
    return Image.asset(poster,
        bundle: bundle,
        fit: fit,
        cacheWidth: 480,
        errorBuilder: (_, __, ___) => placeholder);
  }
}

/// 长列表按需构建，窄窗口把同一批卡片排成横向缩略图条。
class SkillExampleList extends StatelessWidget {
  const SkillExampleList(
      {super.key,
      required this.entries,
      required this.selected,
      required this.onSelected,
      required this.horizontal,
      this.bundle});
  final List<SkillExampleEntry> entries;
  final String? selected;
  final ValueChanged<SkillExampleEntry> onSelected;
  final bool horizontal;
  final AssetBundle? bundle;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return const Center(child: Text('没有找到符合条件的条目'));
    }
    return ListView.separated(
      scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
      padding: horizontal
          ? const EdgeInsets.symmetric(horizontal: 12)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      itemCount: entries.length,
      separatorBuilder: (_, __) =>
          SizedBox(width: 10, height: horizontal ? null : 14),
      itemBuilder: (_, i) {
        final entry = entries[i];
        return SizedBox(
            width: horizontal ? 146 : null,
            child: _ExampleCard(
                entry: entry,
                selected: entry.key == selected,
                compact: horizontal,
                bundle: bundle,
                onTap: () => onSelected(entry)));
      },
    );
  }
}

class _ExampleCard extends StatelessWidget {
  const _ExampleCard(
      {required this.entry,
      required this.selected,
      required this.compact,
      required this.onTap,
      this.bundle});
  final SkillExampleEntry entry;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;
  final AssetBundle? bundle;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final title =
        [if (entry.badge != null) entry.badge!, entry.title].join('  ');
    final cover = ClipRRect(
        borderRadius: BorderRadius.circular(7),
        child: SkillExampleCover(entry: entry, bundle: bundle));
    return Semantics(
        button: true,
        selected: selected,
        excludeSemantics: true,
        label: '${entry.component ? '组件' : '模板'} ${entry.title}',
        onTap: onTap,
        child: Material(
          color: colors.surface,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(
                  color: selected ? colors.primary : colors.outlineVariant,
                  width: selected ? 2 : 1)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
              onTap: onTap,
              hoverColor: colors.primary.withValues(alpha: .055),
              child: Stack(children: [
                Padding(
                    padding: const EdgeInsets.all(7),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (compact)
                            Expanded(child: cover)
                          else
                            AspectRatio(aspectRatio: 16 / 9, child: cover),
                          Padding(
                              padding: EdgeInsets.fromLTRB(
                                  4, compact ? 3 : 8, 4, compact ? 0 : 3),
                              child: Text(title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: compact ? 12 : 14,
                                      fontWeight: FontWeight.w600,
                                      color: selected
                                          ? colors.primary
                                          : colors.onSurface))),
                        ])),
                if (selected)
                  Positioned(
                      top: 8,
                      right: 8,
                      child: DecoratedBox(
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.primary,
                              border:
                                  Border.all(color: colors.surface, width: 2)),
                          child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(CupertinoIcons.check_mark,
                                  size: 14, color: colors.onPrimary)))),
              ])),
        ));
  }
}
