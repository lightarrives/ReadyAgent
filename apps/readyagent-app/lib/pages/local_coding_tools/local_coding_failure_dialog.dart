import 'package:file_selector/file_selector.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_trace.dart';
import 'package:readyagent_ui/widgets/ui_content_dialog.dart';
import 'package:readyagent_ui/widgets/ui_dialog_shell.dart';
import 'package:readyagent_ui/widgets/ui_sheet_header.dart';

class LocalCodingFailureDialog extends StatefulWidget {
  const LocalCodingFailureDialog({
    super.key,
    required this.title,
    required this.message,
    required this.provider,
    required this.stage,
    required this.code,
    required this.trace,
    this.choosePath = chooseLogPath,
  });

  final String title, message, provider, stage, code;
  final LocalCodingTrace trace;
  final Future<String?> Function(String name) choosePath;

  static Future<String?> chooseLogPath(String name) async {
    final location = await getSaveLocation(
      suggestedName: name,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'JSON', extensions: ['json'])
      ],
    );
    return location?.path;
  }

  static Future<bool> saveLog(String name, Future<List<int>> Function() report,
      {Future<String?> Function(String name) choosePath =
          chooseLogPath}) async {
    final location = await choosePath(name);
    if (location == null) return false;
    final data = await report();
    await XFile.fromData(Uint8List.fromList(data),
            name: name, mimeType: 'application/json')
        .saveTo(location);
    return true;
  }

  @override
  State<LocalCodingFailureDialog> createState() =>
      _LocalCodingFailureDialogState();
}

class _LocalCodingFailureDialogState extends State<LocalCodingFailureDialog> {
  bool _saving = false;
  String? _feedback;
  bool _failed = false;

  void _notify(String? text, {bool failed = false}) {
    if (!mounted) return;
    setState(() {
      _feedback = text;
      _failed = failed;
    });
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.code));
      _notify('错误码已复制');
    } catch (_) {
      _notify('复制失败，请选中错误码手动复制。', failed: true);
    }
  }

  Future<void> _download() async {
    if (_saving) return;
    setState(() => _saving = true);
    _notify(null);
    try {
      final name = 'ReadyAgent-${widget.trace.vendor}-${widget.trace.id}.json';
      if (await LocalCodingFailureDialog.saveLog(
          name, widget.trace.exportReport,
          choosePath: widget.choosePath)) {
        _notify('诊断日志已保存');
      }
    } catch (_) {
      _notify('无法保存诊断日志，请换一个文件夹重试。', failed: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final secondary =
        TextStyle(fontSize: 14, height: 1.5, color: scheme.onSurfaceVariant);
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
    Widget detail(String label, String value, {bool copy = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            SizedBox(width: 72, child: Text(label, style: secondary)),
            Expanded(
                child: SelectableText(value,
                    style: TextStyle(
                        fontSize: copy ? 13 : 14,
                        fontWeight: FontWeight.w500,
                        fontFamily: copy ? 'monospace' : null,
                        height: 1.4,
                        color: scheme.onSurface))),
            if (copy)
              IconButton(
                  style: IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      minimumSize: const Size(30, 30)),
                  tooltip: '复制错误码',
                  icon: const Icon(CupertinoIcons.doc_on_doc, size: 16),
                  color: scheme.onSurfaceVariant,
                  onPressed: _copy,
                  constraints:
                      const BoxConstraints(minWidth: 30, minHeight: 28),
                  padding: EdgeInsets.zero),
          ]),
        );
    return UiContentDialog(
      size: UiDialogSize.compact,
      minWidth: 0,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              UiSheetHeader(
                  leading: CircleAvatar(
                      radius: 15,
                      backgroundColor: scheme.errorContainer,
                      child: Icon(CupertinoIcons.exclamationmark,
                          color: scheme.error, size: 19)),
                  title: widget.title,
                  onClose: () => Navigator.pop(context),
                  closeEnabled: !_saving),
              const SizedBox(height: 12),
              Text(widget.message, style: secondary),
              const SizedBox(height: 14),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(10)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  detail('模型服务', widget.provider),
                  detail('失败阶段', widget.stage),
                  detail(
                      '错误码',
                      widget.code.startsWith('LCT-')
                          ? widget.code.split('-').last
                          : widget.code,
                      copy: true),
                ]),
              ),
              const SizedBox(height: 14),
              Text('请下载诊断日志，发送给管理员协助排查。', style: secondary),
              const SizedBox(height: 6),
              Row(children: [
                Icon(CupertinoIcons.shield,
                    size: 15, color: scheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Expanded(
                    child: Text('日志已脱敏，仅保存在本机。',
                        style: secondary.copyWith(fontSize: 12))),
              ]),
              if (_feedback case final text?)
                Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Semantics(
                        liveRegion: true,
                        child: Text(text,
                            style: secondary.copyWith(
                                fontSize: 13,
                                color:
                                    _failed ? scheme.error : scheme.primary)))),
              const SizedBox(height: 18),
              Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                        style: OutlinedButton.styleFrom(
                            side: BorderSide(color: scheme.outlineVariant),
                            shape: shape,
                            foregroundColor: scheme.onSurface),
                        onPressed:
                            _saving ? null : () => Navigator.pop(context),
                        child: const Text('关闭')),
                    FilledButton.icon(
                        style: FilledButton.styleFrom(shape: shape),
                        onPressed: _saving ? null : _download,
                        icon: _saving
                            ? const CupertinoActivityIndicator(radius: 8)
                            : const Icon(CupertinoIcons.arrow_down_to_line,
                                size: 16),
                        label: Text(_saving ? '正在保存…' : '下载诊断日志')),
                  ]),
            ]),
      ),
    );
  }
}
