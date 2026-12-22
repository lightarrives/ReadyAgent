import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_trace.dart';

void main() {
  test(
      'export matches the exact action across bridge sessions, even before persistence',
      () async {
    final dir = await Directory.systemTemp.createTemp('trace-export-');
    addTearDown(() => dir.delete(recursive: true));
    await LocalCodingTrace.run('switch', 'codex', () async {
      final trace = LocalCodingTrace.current!;
      trace.fail('CATALOG_PARSE_FAILED', StackTrace.current);
      for (final i in [2, 1, 0]) {
        await File.fromUri(dir.uri.resolve('bridge-$i-1.json')).writeAsString(
            jsonEncode({
          'time': '$i',
          'operationId': i == 0 ? 'other' : trace.id,
          'stage': 'step$i'
        }));
      }
      await File.fromUri(dir.uri.resolve('bridge-4-1.json')).writeAsString('{');
      final data = jsonDecode(utf8.decode(await trace.exportReport()));
      expect(data['client']['code'], 'CATALOG_PARSE_FAILED');
      expect(data['client']['operationId'], trace.id);
      expect(data['bridge'].map((e) => e['stage']), ['step1', 'step2']);
    }, testDirectory: dir);
  });
  test(
      'only failures write bounded local reports, without exception bodies or home paths',
      () async {
    final dir = await Directory.systemTemp.createTemp('local-trace-');
    addTearDown(() => dir.delete(recursive: true));
    await LocalCodingTrace.run('open', 'codex', () async {},
        testDirectory: dir);
    expect(await dir.list().isEmpty, isTrue);
    for (var i = 0; i < 18; i++) {
      await LocalCodingTrace.run('switch', 'claude', () async {
        final t = LocalCodingTrace.current!;
        t.step('initialize', version: '1.0.22');
        t.step('config.plan');
        t.fail(
            'LCT-CLAUDE_CLI-CONFIG-CONFLICT',
            StackTrace.fromString(
                'error with sk-example @ /Users/person/example.dart:21:22'));
      }, testDirectory: dir);
    }
    final files = await dir.list().toList();
    expect(files.length, 16);
    for (final f in files) {
      final raw = await File(f.path).readAsString();
      expect(raw, isNot(contains('person')));
      expect(raw, isNot(contains('sk-example')));
      expect(raw, contains('example.dart:21:22'));
      expect(raw, contains('config.plan'));
      expect(jsonDecode(raw)['app'], '1.0.22');
    }
  });
}
