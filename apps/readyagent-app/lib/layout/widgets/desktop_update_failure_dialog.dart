import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:bot_toast/bot_toast.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:readyagent_client/services/desktop_update_failure.dart';
import 'package:readyagent_ui/readyagent_ui.dart';
import 'package:url_launcher/url_launcher.dart';

enum UpdateRecovery { retry, redownload }

class DesktopUpdateFailureDialog extends StatelessWidget {
  const DesktopUpdateFailureDialog({super.key, required this.failure});

  final DesktopUpdateFailure failure;

  Future<void> _save() async {
    try {
      final target = await getSaveLocation(
        suggestedName:
            'ReadyAgent-update-${failure.time.millisecondsSinceEpoch}.json',
        acceptedTypeGroups: const [
          XTypeGroup(label: 'JSON', extensions: ['json'])
        ],
      );
      if (target == null) return;
      final data =
          const JsonEncoder.withIndent('  ').convert(await failure.report());
      await File(target.path).writeAsString(data, flush: true);
      BotToast.showText(text: '已保存诊断日志，可发给管理员排查');
    } catch (_) {
      BotToast.showText(text: '日志保存失败，请选择可写入的目录');
    }
  }

  Future<void> _download() async {
    final url = Uri.https(
        'lightarrives.com',
        '/api/agent-bus/v1/app/download/latest',
        Platform.isWindows
            ? {'platform': 'windows'}
            : {
                'platform': 'macos',
                'arch': Abi.current() == Abi.macosArm64 ? 'arm64' : 'x64',
              });
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The browser might be unavailable on a managed desktop.
    }
    BotToast.showText(text: '无法打开浏览器，请前往 lightarrives.com 下载客户端');
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return UiDialogShell(
      size: UiDialogSize.compact,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            UiSheetHeader(
                title: 'ReadyAgent 更新未完成',
                onClose: () => Navigator.pop(context)),
            const SizedBox(height: 14),
            Text(failure.message,
                style: TextStyle(height: 1.55, color: colors.onSurface)),
            const SizedBox(height: 12),
            SelectableText('${failure.stage} · ${failure.code}',
                style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
            const SizedBox(height: 16),
            Wrap(spacing: 8, children: [
              TextButton(onPressed: _save, child: const Text('导出诊断日志')),
              TextButton(onPressed: _download, child: const Text('手动下载安装包')),
            ]),
            const SizedBox(height: 8),
            Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (!const {
                    'signature',
                    'cache',
                    'download',
                    'version',
                    'location'
                  }.contains(failure.reason))
                    OutlinedButton(
                      onPressed: () =>
                          Navigator.pop(context, UpdateRecovery.retry),
                      child: const Text('重试安装'),
                    ),
                  if (failure.reason != 'termination')
                    FilledButton(
                      onPressed: () =>
                          Navigator.pop(context, UpdateRecovery.redownload),
                      child: const Text('重新下载完整包'),
                    ),
                ]),
          ],
        ),
      ),
    );
  }
}
