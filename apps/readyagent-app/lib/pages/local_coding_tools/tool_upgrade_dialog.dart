part of 'local_coding_tools_page.dart';

String? _selectedProviderName(WidgetRef ref, String providerId) {
  final providers = ref.read(modelProvidersProvider).value;
  final provider = providers?.where((p) => p.id == providerId).firstOrNull;
  if (provider == null) BotToast.showText(text: '模型服务已变更，请重新选择');
  return provider?.name;
}

class _UpgradeAppIcon extends StatelessWidget {
  const _UpgradeAppIcon({required this.vendor});

  final LocalCodingVendor vendor;

  @override
  Widget build(BuildContext context) {
    // Trim each PNG's transparent margin so its artwork fills the same 32 px.
    final scale = switch (vendor) {
      LocalCodingVendor.codex => 1254 / 838,
      LocalCodingVendor.claude => 256 / 240,
      LocalCodingVendor.workBuddy => 128 / 102,
    };
    final asset = vendor == LocalCodingVendor.codex
        ? 'assets/icons/providers/codex-app-transparent.png'
        : _brand(vendor).appIcon;
    return SizedBox.square(
      dimension: 32,
      child: ClipRect(
        child: Transform.scale(
          scale: scale,
          child: Image.asset(asset, package: ClientAssets.packageName,
              excludeFromSemantics: true),
        ),
      ),
    );
  }
}

class _ToolUpgradeDialog extends StatelessWidget {
  const _ToolUpgradeDialog({
    required this.vendor,
    required this.updates,
    this.providerName,
    this.otherChanges = const [],
  });

  final LocalCodingVendor vendor;
  final List<LocalCodingToolState> updates;
  final String? providerName;
  final List<String> otherChanges;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = vendor.displayName;
    final switching = providerName != null;
    final completeClaude = updates.any((tool) =>
        tool.target == LocalCodingTarget.claudeDesktop &&
        tool.installedVersion == tool.upgradeVersion);
    final action = completeClaude ? '补齐' : '升级';
    final title = completeClaude
        ? (switching ? '补齐 Claude 工作区并切换到$providerName？' : '补齐工作区并打开 Claude？')
        : (switching ? '升级 $name 并切换到$providerName？' : '升级并打开 $name？');
    final description = completeClaude
        ? '将下载完整离线安装包，保留现有配置。完成后会自动${switching ? '切换服务并检测连接' : '打开 Claude'}。'
        : !switching
        ? '升级会保留现有配置，完成后自动打开 $name 桌面端。'
        : vendor == LocalCodingVendor.workBuddy
            ? '升级后会保留现有配置，并将所选服务的模型添加到 WorkBuddy。'
            : '切换前需要更新以下组件。ReadyAgent 会备份原配置，并在切换后检测连接。';
    final hasDesktop = updates.any((t) => t.target.isDesktop);
    final desktopName =
        vendor == LocalCodingVendor.codex ? 'ChatGPT（Codex 桌面端）' : '$name 桌面端';
    final border = scheme.outlineVariant.withValues(alpha: .65);
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
    final detailStyle =
        TextStyle(fontSize: 14, height: 1.5, color: scheme.onSurfaceVariant);
    final notes = [
      if (vendor == LocalCodingVendor.claude && hasDesktop)
        '离线包约 2.3–2.6 GB，包含工作区和内置运行组件。',
      if (updates.any((tool) => tool.canAdopt)) '命令行将安装到标准位置，并更新终端命令路径。',
      ...otherChanges,
    ];
    return UiContentDialog(
      child: SizedBox(
        width: switching ? 624 : 552,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                UiSheetHeader(
                  title: title,
                  // Align the artwork with the visible glyphs in the title.
                  leading: Transform.translate(
                    offset: const Offset(0, 2),
                    child: _UpgradeAppIcon(vendor: vendor),
                  ),
                  onClose: () => Navigator.pop(context, false),
                ),
                const SizedBox(height: 10),
                Text(description, style: detailStyle),
                const SizedBox(height: 16),
                Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                      border: Border.all(color: border),
                      borderRadius: BorderRadius.circular(8)),
                  child: Table(
                    columnWidths: const {
                      0: FlexColumnWidth(1.15),
                      1: FlexColumnWidth(),
                      2: FlexColumnWidth()
                    },
                    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                    border: TableBorder(
                        horizontalInside: BorderSide(color: border)),
                    children: [
                      TableRow(
                        decoration:
                            BoxDecoration(color: scheme.surfaceContainerLow),
                        children: [
                          for (final label in ['组件', '当前版本', completeClaude ? '补齐后' : '升级后'])
                            _cell(
                                label,
                                detailStyle.copyWith(
                                    fontWeight: FontWeight.w600))
                        ],
                      ),
                      for (final tool in [
                        ...updates.where((t) => t.target.isDesktop),
                        ...updates.where((t) => t.target.isCli)
                      ])
                        TableRow(children: [
                          _cell(
                              tool.target == LocalCodingTarget.claudeCli
                                  ? 'Claude Code CLI'
                                  : localCodingTargetName(tool.target),
                              detailStyle.copyWith(color: scheme.onSurface)),
                          _cell(tool.installedVersion, detailStyle),
                          _cell(
                              completeClaude && tool.target.isDesktop
                                  ? '完整离线版'
                                  : tool.upgradeVersion,
                              detailStyle.copyWith(
                                  color: scheme.onSurface,
                                  fontWeight: FontWeight.w600)),
                        ]),
                    ],
                  ),
                ),
                for (final note in notes)
                  Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(note, style: detailStyle)),
                if (switching && hasDesktop) ...[
                  const SizedBox(height: 12),
                  _NoticeStrip(text: '升级前请先完全退出 $desktopName。'),
                ],
                const SizedBox(height: 20),
                Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                          style: OutlinedButton.styleFrom(shape: shape),
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('取消')),
                      FilledButton(
                          style: FilledButton.styleFrom(
                              shape: shape,
                              backgroundColor: _toolActionColor(scheme)),
                          onPressed: () => Navigator.pop(context, true),
                          child: Text(switching ? '$action并切换' : '$action并打开')),
                    ]),
              ]),
        ),
      ),
    );
  }

  Widget _cell(String text, TextStyle style) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Text(text, style: style),
      );
}
