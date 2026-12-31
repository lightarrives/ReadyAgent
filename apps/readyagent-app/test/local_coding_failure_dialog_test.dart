import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexwork/pages/local_coding_tools/local_coding_failure_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:readyagent_client/pages/local_coding_tools/models/local_coding_models.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_trace.dart';
import 'package:readyagent_ui/themes/app_theme.dart';

void main() {
  test(
      'diagnostics save only the displayed attempt and safe installation fields',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    PackageInfo.setMockInitialValues(
        appName: 'ReadyAgent',
        packageName: 'test',
        version: '1.0.28',
        buildNumber: '12801',
        buildSignature: '');
    final dir = await Directory.systemTemp.createTemp('installation-report-');
    addTearDown(() => dir.delete(recursive: true));
    final destination = File.fromUri(dir.uri.resolve('export.json'));
    const target = LocalCodingTarget.claudeDesktop;
    const code = 'LCT-CLAUDE_DESKTOP-INSTALL-UPGRADE_FAILED';
    const detail = '预期版本 19.9903.1，实际检测到 1.0.0，请检查是否存在多个版本。';
    const tool = LocalCodingToolState(
        target: target,
        generation: 1,
        uiState: LocalCodingToolUiState.installedUnmanaged,
        installedVersion: '1.0.0',
        installationId: 'private-id',
        verificationLevel: 'l0',
        nextActions: [],
        components: [
          LocalCodingComponent(
              id: LocalCodingComponent.claudeZhOffline,
              state: LocalCodingComponentState.missing,
              version: '19.56994.1')
        ]);
    Future<List<int>> report(String message,
            [String bridgeVersion = '0.3.0-dev']) =>
        LocalCodingTrace.exportDiagnostics(
            LocalCodingDiagnostics(
                target: target,
                bridgeVersion: bridgeVersion,
                suggestions: ['private-note'],
                stage: 'detecting',
                kind: 'install',
                errorCode: code,
                occurredAt: '2025-01-01T00:00:18Z',
                errorDetail: message),
            tool,
            testDirectory: dir);
    Future<void> archive(int index, String toolId, String time) =>
        File.fromUri(dir.uri.resolve('bridge-100-$index.json'))
            .writeAsString(jsonEncode({
              'target': toolId,
              'kind': 'install',
              'stage': 'detecting',
              'code': code,
              'time': time,
              'raw': 'private-raw',
              'stack': ['install.go:$index']
            }))
            .then((_) {});
    await archive(1, target.id, '2025-01-01T00:00:18.800Z');
    await archive(
        2, LocalCodingTarget.codexDesktop.id, '2025-01-01T00:00:18.800Z');
    await archive(3, target.id, '2025-01-01T00:00:17Z');
    expect(
        await LocalCodingFailureDialog.saveLog(
            'export.json', () => report(detail),
            choosePath: (_) async => destination.path),
        isTrue);
    final text = await destination.readAsString();
    final result = jsonDecode(text);
    expect(result['client']['detail'], detail);
    expect(result['client']['arch'], isNotEmpty);
    expect(result['client']['bridgeVersion'], '0.3.0-dev');
    final release = jsonDecode(utf8.decode(await report(detail, '1.0.28+12801')));
    expect(release['client']['bridgeVersion'], '1.0.28+12801');
    expect(utf8.decode(await report(detail, '1.0.28+private-key')),
        isNot(contains('private-key')));
    final native =
        jsonDecode(utf8.decode(await report('Windows HRESULT 0x80070005')));
    expect(native['client']['nativeError'], 'Windows HRESULT 0x80070005');
    expect(utf8.decode(await report('Windows HRESULT 0x80070005 private-key')),
        isNot(contains('private-key')));
    expect(
        result['client']['snapshot']['components']['claude_zh_offline']
            ['state'],
        'missing');
    expect(result['bridge'].single['stack'], ['install.go:1']);
    expect(text, isNot(contains('private-')));
    await archive(4, target.id, '2025-01-01T00:00:18.900Z');
    final redacted = utf8.decode(await report('private-value /test/path'));
    expect(jsonDecode(redacted)['bridge'], isEmpty);
    expect(redacted, isNot(contains('private-')));
    expect(
        await LocalCodingFailureDialog.saveLog(
            'export.json', () => throw StateError('cancel'),
            choosePath: (_) async => null),
        isFalse);
  });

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
