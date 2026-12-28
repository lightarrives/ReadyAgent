import 'dart:async';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:readyagent_client/services/app_update_service.dart';
import 'package:readyagent_client/services/desktop_update_service.dart';
import 'package:readyagent_ui/readyagent_ui.dart';

import 'desktop_update_failure_dialog.dart';
import 'forced_update_dialog.dart';
import 'sidebar_update_controller.dart';
import 'sidebar_update_event.dart';
import 'sidebar_update_install_command.dart';
import 'sidebar_update_indicator.dart';

class SidebarUpdateSection extends StatefulWidget {
  const SidebarUpdateSection({super.key, this.collapsed = false});

  final bool collapsed;

  @override
  State<SidebarUpdateSection> createState() => _SidebarUpdateSectionState();
}

class _SidebarUpdateSectionState extends State<SidebarUpdateSection>
    with WidgetsBindingObserver {
  final _update = SidebarUpdateController();
  Timer? _pollTimer;
  DateTime? _lastAutomaticCheck;
  bool _refreshingUpdateInfo = false;
  bool _restoringUpdateInfo = false;
  int _updateRevision = 0;
  StreamSubscription<Map<String, dynamic>>? _updateEventSub;
  bool _restartDialogVisible = false;
  bool _failureDialogVisible = false;

  /// 强制升级：弹窗显示期间跟着侧栏的升级状态刷新。
  final _forcedStatus =
      ValueNotifier<(SidebarUpdateState?, double?)>((null, null));
  bool _forcedDialogVisible = false;
  late final _installCommand = SidebarUpdateInstallCommand(
    controller: _update,
    install: () =>
        DesktopUpdateService.installPendingUpdate(restartWhenReady: true),
    onChanged: (change) {
      if (mounted) _updateState(change);
    },
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (PlatformUtils.isDesktop) {
      _pollTimer = Timer.periodic(const Duration(hours: 4), (_) {
        unawaited(_restoreAndRefreshAppUpdateInfo());
      });
      DesktopUpdateService.registerUpdateEventHandler();
      _updateEventSub =
          DesktopUpdateService.updateEvents.listen(_onUpdateEvent);
      unawaited(_restoreAndRefreshAppUpdateInfo());
    } else {
      unawaited(_restoreAndRefreshAppUpdateInfo());
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _updateEventSub?.cancel();
    _forcedStatus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final lastCheck = _lastAutomaticCheck;
    if (state == AppLifecycleState.resumed &&
        (lastCheck == null ||
            DateTime.now().difference(lastCheck) >=
                const Duration(minutes: 5))) {
      unawaited(_restoreAndRefreshAppUpdateInfo());
    }
  }

  void _updateState(VoidCallback update) {
    final before = _update.snapshot;
    update();
    if (_update.snapshot == before) return;
    _updateRevision++;
    _forcedStatus.value = (_update.stage, _update.progress);
    setState(() {});
  }

  void _onUpdateEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final parsed = SidebarUpdateEvent.fromMap(event);
    if (parsed == null) return;
    _updateState(() => _update.accept(parsed));
    if (parsed.type == SidebarUpdateEventType.installFailed) {
      unawaited(_recoverInstall());
    }
    if (parsed.type == SidebarUpdateEventType.installReady) {
      unawaited(_promptRestart());
    }
  }

  Future<void> _restoreAndRefreshAppUpdateInfo() async {
    if (_restoringUpdateInfo) return;
    _restoringUpdateInfo = true;
    _lastAutomaticCheck = DateTime.now();
    final revision = _updateRevision;
    try {
      final nativeState = await DesktopUpdateService.getUpdateState();
      if (!mounted) return;
      if (revision == _updateRevision) {
        _updateState(() => _update.restoreSnapshot(
              pendingInstall:
                  nativeState.pendingInstall && !nativeState.cacheReady,
              cacheReady: nativeState.cacheReady,
              downloading: nativeState.downloading,
              buildNumber: nativeState.pendingBuildNumber.isEmpty
                  ? null
                  : nativeState.pendingBuildNumber,
            ));
      }
      if (_update.stage == SidebarUpdateState.readyToRestart) {
        unawaited(_promptRestart());
      }
      await _refreshAppUpdateInfo();
    } finally {
      _restoringUpdateInfo = false;
    }
  }

  Future<void> _refreshAppUpdateInfo() async {
    if (_refreshingUpdateInfo) return;
    _refreshingUpdateInfo = true;
    try {
      final info = await AppUpdateService().fetchUpdateInfo();
      if (!mounted) return;
      if (info == null) return;
      _updateState(
        () => _update.applyServerUpdateAvailability(
          info.isUpdateAvailable,
          latestBuildNumber: info.latestBuildNumber,
        ),
      );
      if ((PlatformUtils.isMacOS || PlatformUtils.isWindows) && info.isForced) {
        unawaited(_showForcedUpdate(info));
      }
      // 自动下载只在 available 时触发；failed 状态不自动重试，避免
      // "下载中→失败→又显示新版本发布了→点击又失败"的循环。
      if ((PlatformUtils.isMacOS || PlatformUtils.isWindows) &&
          info.isUpdateAvailable &&
          _update.stage == SidebarUpdateState.available) {
        _updateState(() => _update.markDownloadStarted(info.latestBuildNumber));
        final launched = await DesktopUpdateService.checkAndDownloadUpdate(
          feedUrl: AppUpdateService.appcastUrl(),
        );
        if (!mounted || launched) return;

        final nativeState = await DesktopUpdateService.getUpdateState();
        if (!mounted) return;
        _updateState(
          nativeState.pendingInstall
              ? () =>
                  _update.restorePendingInstall(nativeState.pendingBuildNumber)
              : _update.markDownloadFailed,
        );
      }
    } finally {
      _refreshingUpdateInfo = false;
    }
  }

  Future<void> _checkForUpdatesFromSidebar() async {
    switch (_update.primaryAction) {
      case SidebarUpdateAction.recover:
        await _recoverInstall();
        return;
      case SidebarUpdateAction.none:
        return;
      case SidebarUpdateAction.prepare:
      case SidebarUpdateAction.restart:
        await _executeInstall();
        return;
      case SidebarUpdateAction.download:
        break;
    }
    // 下载路径：直接进入 downloading，失败后停在 failed，不回退 available。
    _updateState(() => _update.markDownloadStarted(_update.pendingBuildNumber));
    try {
      final launched = await DesktopUpdateService.checkAndDownloadUpdate(
        feedUrl: AppUpdateService.appcastUrl(),
      );
      if (!mounted) return;
      if (!launched) {
        _updateState(_update.markDownloadFailed);
        BotToast.showText(text: '下载失败，请稍后在设置页检查更新');
      }
    } catch (e) {
      if (!mounted) return;
      _updateState(_update.markDownloadFailed);
      BotToast.showText(text: '下载失败：$e');
    }
    unawaited(_refreshAppUpdateInfo());
  }

  Future<void> _promptRestart() async {
    // 强制升级弹窗里已经有重启按钮，不再叠一个可以选「稍后」的确认框。
    if (_forcedDialogVisible) return;
    if (!mounted || _restartDialogVisible || !_update.claimRestartPrompt()) {
      return;
    }
    _restartDialogVisible = true;
    try {
      final confirmed = await showUiConfirmDialog(
        context,
        title: '安装已就绪',
        description: '升级已准备就绪，是否立即重启应用完成升级？',
        cancelLabel: '稍后',
        confirmLabel: '确定',
      );
      if (!confirmed ||
          !mounted ||
          _update.primaryAction != SidebarUpdateAction.restart) {
        return;
      }
      await _executeInstall();
    } finally {
      _restartDialogVisible = false;
    }
  }

  Future<void> _showForcedUpdate(AppUpdateInfo info) async {
    if (_forcedDialogVisible || !mounted) return;
    _forcedDialogVisible = true;
    _forcedStatus.value = (_update.stage, _update.progress);
    try {
      await showForcedUpdateDialog(
        context,
        version: info.latestVersion,
        downloadUrl: info.downloadUrl,
        status: _forcedStatus,
        onDownload: () => unawaited(_checkForUpdatesFromSidebar()),
        onInstall: () => unawaited(_executeInstall()),
      );
    } finally {
      _forcedDialogVisible = false;
    }
  }

  Future<void> _recoverInstall() async {
    final failure = DesktopUpdateService.lastFailure;
    if (failure == null || _failureDialogVisible || !mounted) return;
    _failureDialogVisible = true;
    final UpdateRecovery? choice;
    try {
      choice = await showDialog<UpdateRecovery>(
        context: context,
        builder: (_) => DesktopUpdateFailureDialog(failure: failure),
      );
    } finally {
      _failureDialogVisible = false;
    }
    if (!mounted ||
        choice == null ||
        _update.primaryAction != SidebarUpdateAction.recover) {
      return;
    }
    if (choice == UpdateRecovery.retry) {
      _updateState(() => _update.markDownloadComplete());
      await _executeInstall();
      return;
    }
    _updateState(() => _update.markDownloadStarted(_update.pendingBuildNumber));
    final result = await DesktopUpdateService.redownload();
    if (!mounted) return;
    if (result == DesktopUpdateCheckResult.downloaded) {
      BotToast.showText(text: '完整包已下载，请点击安装并重启');
    } else if (result == DesktopUpdateCheckResult.upToDate) {
      BotToast.showText(text: '当前没有可用更新');
    } else if (result != DesktopUpdateCheckResult.failed) {
      _updateState(() => _update.accept(
          const SidebarUpdateEvent(SidebarUpdateEventType.installFailed)));
      BotToast.showText(text: '更新组件暂不可用或仍在运行，请稍后重试');
    }
  }

  Future<void> _executeInstall() async {
    final restarting = _update.primaryAction == SidebarUpdateAction.restart;
    final result = await _installCommand.execute();
    if (!mounted ||
        result != UpdateInstallResult.failed ||
        DesktopUpdateService.lastFailure != null) {
      return;
    }
    BotToast.showText(text: restarting ? '重启失败，请稍后重试' : '安装失败，请稍后重试');
  }

  @override
  Widget build(BuildContext context) {
    if (!_update.hasUpdate) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SidebarUpdateIndicator(
        collapsed: widget.collapsed,
        state: _update.stage!,
        progress: _update.progress,
        onTap: _update.isBusy ? null : _checkForUpdatesFromSidebar,
      ),
    );
  }
}
