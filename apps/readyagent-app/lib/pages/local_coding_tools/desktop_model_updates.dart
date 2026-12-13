part of 'local_coding_tools_page.dart';

/// Mounted by the workspace shell so navigation never re-arms the timer.
class DesktopModelUpdates extends ConsumerStatefulWidget {
  const DesktopModelUpdates({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<DesktopModelUpdates> createState() =>
      _DesktopModelUpdatesState();
}

class _DesktopModelUpdatesState extends ConsumerState<DesktopModelUpdates> {
  late final Timer _timer;
  Future<void> _dialogs = Future.value();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(hours: 6), (_) => _refresh());
    unawaited(_afterInspection());
  }

  Future<void> _afterInspection() async {
    // Let the initial inspection finish repairing managed installations first.
    try {
      await ref.read(localCodingToolsProvider.future);
    } catch (_) {
      // Each refresh verifies the current configuration in a fresh session.
    }
    if (mounted) _refresh();
  }

  void _refresh() {
    for (final vendor in LocalCodingVendor.profileVendors) {
      if (!ref.read(_serviceSwitchesProvider).contains(vendor)) {
        unawaited(_check(vendor));
      }
    }
  }

  Future<void> _check(LocalCodingVendor vendor) async {
    var accepted = false;
    try {
      await ref.read(localCodingToolsProvider.notifier).refreshDesktopModels(
        vendor.desktopTarget,
        confirmDesktopRestart: () async {
          // Fetch independently, but never stack two restart dialogs.
          final previous = _dialogs;
          final done = Completer<void>();
          _dialogs = done.future;
          try {
            await previous;
            if (!mounted || ref.read(_serviceSwitchesProvider).contains(vendor)) {
              return false;
            }
            accepted = await _confirmDesktopRestart(context, vendor);
            return accepted;
          } finally {
            done.complete();
          }
        },
      );
      if (mounted && accepted) {
        BotToast.showText(text: '已重启 ${vendor.displayName}，模型列表已更新');
      }
    } catch (error) {
      // A failed background lookup is silent. An explicit restart isn't.
      if (mounted && accepted) BotToast.showText(text: _userMessage(error));
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

Future<bool> _confirmDesktopRestart(
    BuildContext context, LocalCodingVendor vendor) async {
  if (!context.mounted) return false;
  final desktopName =
      vendor == LocalCodingVendor.codex ? 'Codex（ChatGPT）' : vendor.displayName;
  final restart = await showDialog<bool>(
    context: context,
    builder: (dialog) => UiContentDialog(
      size: UiDialogSize.compact,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            UiSheetHeader(
              title: '发现新模型，立即重启 ${vendor.displayName}？',
              leading: Transform.translate(
                offset: const Offset(0, 2),
                child: _UpgradeAppIcon(vendor: vendor),
              ),
              onClose: () => Navigator.pop(dialog, false),
            ),
            const SizedBox(height: 12),
            Text(
              '模型列表已更新，重启 $desktopName 后即可使用新模型。重启可能中断正在运行的任务，请先保存工作。',
              style: TextStyle(
                  height: 1.5,
                  color: Theme.of(dialog).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: const Text('稍后'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: const Text('立即重启'),
                  ),
                ]),
          ],
        ),
      ),
    ),
  );
  return context.mounted && restart == true;
}
