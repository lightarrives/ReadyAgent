import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexwork/pages/local_coding_tools/local_coding_failure_dialog.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_trace.dart';
import 'package:readyagent_ui/themes/app_theme.dart';

void main() {
  for (final narrow in [false, true]) {
    testWidgets(
        'diagnostic dialog copies and saves only its operation, narrow=$narrow',
        (tester) async {
      tester.view.physicalSize =
          narrow ? const Size(375, 650) : const Size(1080, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('dialog-save-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File.fromUri(dir.uri.resolve('report.json'));
      const code = 'LCT-CODEX_DESKTOP-CONFIG-CATALOG_PARSE_FAILED';
      String? copied;
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      late LocalCodingTrace trace;
      await LocalCodingTrace.run('switch', 'codex', () async {
        trace = LocalCodingTrace.current!;
        trace.step('config.plan');
        trace.fail(code, StackTrace.current);
      });
      var attempt = 0;
      await tester.pumpWidget(MaterialApp(
          theme: narrow ? AppTheme.dark() : AppTheme.light(),
          home: Builder(
              builder: (context) => Scaffold(
                  body: TextButton(
                      onPressed: () => showDialog<void>(
                          context: context,
                          builder: (_) => LocalCodingFailureDialog(
                                title: 'Codex 模型服务切换失败',
                                message: 'Codex 无法加载新的模型列表，原有配置已保留。',
                                provider: narrow
                                    ? '测试长名称中转服务商 Example Provider'
                                    : '蜂桥 BeeBridge',
                                stage: '校验模型列表',
                                code: code,
                                trace: trace,
                                choosePath: (name) async {
                                  expect(name, endsWith('.json'));
                                  attempt++;
                                  if (attempt == 1) return null;
                                  if (attempt == 2) {
                                    throw const FileSystemException(
                                        'test only');
                                  }
                                  return file.path;
                                },
                              )),
                      child: const Text('show'))))));
      await tester.tap(find.text('show'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('复制错误码'));
      await tester.pumpAndSettle();
      expect(copied, code);
      for (var i = 0; i < 3; i++) {
        final download = find.text('下载诊断日志');
        await tester.ensureVisible(download);
        await tester.pumpAndSettle();
        await tester.tap(download);
        await tester.pump();
        for (var retry = 0;
            retry < 50 && find.text('正在保存…').evaluate().isNotEmpty;
            retry++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        expect(find.text('正在保存…'), findsNothing);
        await tester.pumpAndSettle();
        if (i == 0) expect(file.existsSync(), isFalse);
        if (i == 1) expect(find.textContaining('无法保存'), findsOneWidget);
      }
      final result = jsonDecode(file.readAsStringSync());
      expect(result['client']['operationId'], trace.id);
      expect(result['client']['code'], code);
      expect(result['client']['steps'], contains(endsWith('config.plan')));
      expect(find.text('诊断日志已保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
