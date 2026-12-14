// Explicit live verification: real domestic skill and employee CDN, no Bus/mock server.
import 'dart:convert';
import 'package:readyagent_client/pages/skills/services/skill_example_artifact.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:readyagent_client/config/community_resources.dart';
import 'package:readyagent_client/pages/local_workspace/services/community_employee_catalog.dart';
import 'package:readyagent_client/pages/local_workspace/services/community_skill_catalog.dart';
import 'package:readyagent_client/pages/local_workspace/services/community_skill_installer.dart';

class _RealHttp extends HttpOverrides {}

Future<void> batches<T>(List<T> items, Future<void> Function(T) fn) async {
  for (var i = 0; i < items.length; i += 4) {
    await Future.wait(
        items.sublist(i, i + 4 < items.length ? i + 4 : items.length).map(fn));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const live = bool.fromEnvironment('VERIFY_GITHUB');
  test(
      'all live official images and packages use anonymous trusted hosts',
      () => HttpOverrides.runWithHttpOverrides(() async {
            SharedPreferences.setMockInitialValues({});
            final audit = <Map<String, Object?>>[];
            final counts = <String, Object?>{};
            Dio client(String base) {
              final dio = Dio(BaseOptions(
                  baseUrl: base,
                  followRedirects: false,
                  connectTimeout: const Duration(seconds: 8),
                  receiveTimeout: const Duration(seconds: 15)));
              dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
                expect(o.uri.host, 'file.zbwork.cn');
                expect(o.uri.origin, Uri.parse(base).origin);
                expect(o.uri.path, startsWith(Uri.parse(base).path));
                expect(o.method, 'GET');
                expect(
                    o.headers.keys
                        .any((k) => k.toLowerCase() == 'authorization'),
                    false);
                expect(o.uri.scheme, 'https');
                h.next(o);
              }, onResponse: (r, h) {
                audit.add({
                  'host': r.requestOptions.uri.host,
                  'path': r.requestOptions.uri.path,
                  'status': r.statusCode
                });
                h.next(r);
              }));
              addTearDown(() => dio.close(force: true));
              return dio;
            }

            try {
              final employeeDio = client(CommunityResources.agentsBaseUrl);
              final skillDio = client(CommunityResources.skillsBaseUrl);
              final employees =
                  await CommunityEmployeeCatalog(dio: employeeDio).fetch();
              final skillClient = CommunitySkillCatalog(dio: skillDio);
              final data = await skillClient.fetch();
              final rows = (data['items'] as List).cast<Map>();
              expect(employees, isNotEmpty);
              expect(rows, isNotEmpty);
              expect(rows.length, data['total']);
              final ids = rows.map((r) => r['skill_uuid']).toSet();
              for (final e in employees) {
                expect(ids.containsAll(e['skill_uuids'] as List), true);
              }
              final images = {
                for (final e in employees) e['avatar_url'] as String? ?? '',
                for (final s in rows) s['icon_url'] as String? ?? ''
              }..remove('');
              await batches(images.toList(), (url) async {
                if (url.startsWith('asset://')) return;
                final dio = url.startsWith(CommunityResources.agentsBaseUrl)
                    ? employeeDio
                    : skillDio;
                final response = await dio.get<List<int>>(url,
                    options: Options(responseType: ResponseType.bytes));
                expect(
                    sha256.convert(response.data!).toString(),
                    Uri.parse(url)
                        .pathSegments
                        .expand((s) => s.split('.'))
                        .singleWhere(
                            (s) => RegExp(r'^[0-9a-f]{64}$').hasMatch(s)));
                final codec = await ui
                    .instantiateImageCodec(Uint8List.fromList(response.data!));
                final frame = await codec.getNextFrame();
                expect(frame.image.width, greaterThan(0));
                expect(frame.image.height, greaterThan(0));
                frame.image.dispose();
                codec.dispose();
              });
              counts['employees'] = employees.length;
              counts['images'] = images.length;
              await batches(rows, (row) async {
                final bundle = await skillClient
                    .downloadBundle(row['skill_uuid'] as String);
                final parsed = parseCommunitySkillBundle({
                  'bytes': bundle.bytes,
                  'sha256': bundle.sha256,
                  'code': row['code'] as String,
                  'version': row['latest_version'] as String
                });
                expect((parsed['prompt'] as String).trim().isNotEmpty, true);
              });
              counts['packages'] = rows.length;
              final dir = await Directory.systemTemp
                  .createTemp('readyagent-live-examples-');
              addTearDown(() => dir.delete(recursive: true));
              const previews = {
                'fredtalk': 'T01j',
                'hyperframes': 'ai-answer-rank',
                'claude-video-editing-skills': 'depth-type',
                'motiongit': '605',
              };
              for (final entry in previews.entries) {
                final row = rows.singleWhere((row) => row['code'] == entry.key);
                expect(row['example_code'], entry.key);
                final example = await SkillExampleArtifact.load(entry.key,
                    dio: skillDio,
                    cacheDirectory: dir,
                    offlineFallback: false,
                    published: row['example_code'] != null);
                final item = example!.library!.items
                    .singleWhere((i) => i.id == entry.value);
                final cover = await example.bundle!.load(item.poster!);
                expect(cover.lengthInBytes, greaterThan(0));
                final video = await example.bundle!.load(item.video!.asset);
                expect(video.getUint32(4), 0x66747970, reason: entry.key);
              }
              counts['videoPreviews'] = previews.length;
              counts['status'] = 'passed';
              expect(
                  audit
                      .where((e) => (e['path'] as String).startsWith(
                          '${Uri.parse(CommunityResources.skillsBaseUrl).path}packages/'))
                      .length,
                  rows.length);
              debugPrint('Live resource verification passed: $counts');
            } finally {
              await File('/tmp/github-live-resource-audit.json').writeAsString(
                  const JsonEncoder.withIndent('  ')
                      .convert({'checks': counts, 'requests': audit}));
            }
          }, _RealHttp()),
      skip: !live,
      timeout: const Timeout(Duration(minutes: 8)));
}
