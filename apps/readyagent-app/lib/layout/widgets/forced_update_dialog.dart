import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:readyagent_ui/readyagent_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'sidebar_update_state.dart';

/// 强制升级：当前版本低于升级清单里的最低可用版本时弹出，关不掉。
/// 状态跟着侧栏的升级进度走；下载失败可以重试，也可以直接下载安装包手动安装。
/// 不拦退出：用户退出后再打开会再次弹出。
Future<void> showForcedUpdateDialog(
  BuildContext context, {
  required String version,
  required String downloadUrl,
  required ValueListenable<(SidebarUpdateState?, double?)> status,
  required VoidCallback onDownload,
  required VoidCallback onInstall,
}) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => PopScope(
        canPop: false,
        child: ForcedUpdateDialog(
            version: version,
            downloadUrl: downloadUrl,
            status: status,
            onDownload: onDownload,
            onInstall: onInstall),
      ),
    );

class ForcedUpdateDialog extends StatelessWidget {
  const ForcedUpdateDialog(
      {super.key,
      required this.version,
      required this.downloadUrl,
      required this.status,
      required this.onDownload,
      required this.onInstall});
  final String version;
  final String downloadUrl;
  final ValueListenable<(SidebarUpdateState?, double?)> status;
  final VoidCallback onDownload;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return UiDialogShell(
      size: UiDialogSize.compact,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 26, 28, 24),
        child: ValueListenableBuilder(
          valueListenable: status,
          builder: (context, value, _) {
            final (stage, progress) = value;
            final busy = stage?.isBusy ?? false;
            final ready = stage == SidebarUpdateState.downloaded ||
                stage == SidebarUpdateState.readyToRestart;
            final failed = stage == SidebarUpdateState.failed;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(CupertinoIcons.arrow_2_circlepath_circle_fill,
                    size: 40, color: colors.primary),
                const SizedBox(height: 14),
                Text('需要升级后才能继续使用',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: colors.onSurface)),
                const SizedBox(height: 8),
                Text('当前版本已停止支持，请升级到 v$version。新版会自动下载，装好后重启即可。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 14,
                        height: 1.55,
                        color: colors.onSurfaceVariant)),
                const SizedBox(height: 22),
                if (busy) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                        value: stage == SidebarUpdateState.downloading
                            ? progress
                            : null,
                        minHeight: 8,
                        backgroundColor: colors.surfaceContainerHighest,
                        color: colors.primary),
                  ),
                  const SizedBox(height: 8),
                  Text(
                      stage == SidebarUpdateState.downloading &&
                              progress != null
                          ? '${stage!.title} ${(progress * 100).round()}%'
                          : stage!.title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 12, color: colors.onSurfaceVariant)),
                ] else if (stage == SidebarUpdateState.installFailed)
                  FilledButton(
                      onPressed: onDownload, child: const Text('查看失败原因和重试'))
                else if (ready)
                  FilledButton(
                      onPressed: onInstall,
                      child: Text(stage == SidebarUpdateState.readyToRestart
                          ? '立即重启升级'
                          : '安装并重启')),
                if (!busy && !ready) ...[
                  if (failed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text('下载失败，可以重试，或直接下载安装包手动安装。',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: colors.error)),
                    ),
                  FilledButton(
                      onPressed: onDownload,
                      child: Text(failed ? '重试' : '立即升级')),
                ],
                if (!ready) ...[
                  const SizedBox(height: 8),
                  TextButton(
                      onPressed: () => launchUrl(Uri.parse(downloadUrl),
                          mode: LaunchMode.externalApplication),
                      child: const Text('下载安装包手动安装')),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
