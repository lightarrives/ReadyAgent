import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/config/community_resources.dart';
import 'package:readyagent_client/config/skill_resources.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('upgrade rechecks a fresh legacy index and preserves it offline', () async {
    const path = 'catalog/v1/skills.json';
    const key = 'skill-index-v1.${CommunityResources.skillsBaseUrl}$path';
    SharedPreferences.setMockInitialValues({
      key: jsonEncode({
        'checked': DateTime.now().millisecondsSinceEpoch,
        'data': {'total': 7},
      }),
    });
    final dio = SkillResources.client();
    var offline = true;
    var requests = 0;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
      requests++;
      expect(req.uri.queryParameters['r'], isNotEmpty);
      if (offline) return handler.reject(DioException(requestOptions: req));
      handler.resolve(Response(
          requestOptions: req, statusCode: 200, data: {'total': 11}));
    }));
    Future<int> fetch() => SkillResources.index(
        dio, path, (json) async => json['total'] as int, cache: true);
    expect(await fetch(), 7);
    expect(requests, 1);
    offline = false;
    expect(await fetch(), 11);
    expect(await fetch(), 11);
    expect(requests, 2);
  });

  test('indexes are reused for a day and revalidated against the same origin',
      () async {
    SharedPreferences.setMockInitialValues({});
    const path = 'catalog/v1/skills.json';
    final dio = SkillResources.client();
    final hosts = <String>[];
    var checkTag = false;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
      hosts.add(req.uri.host);
      expect(req.headers['If-None-Match'], checkTag ? '"v1"' : null);
      handler.resolve(Response(
          requestOptions: req,
          statusCode: checkTag ? 304 : 200,
          headers: Headers.fromMap({
            'etag': ['"v1"']
          }),
          data: checkTag ? null : {'version': 1}));
    }));
    Future<int> fetch() =>
        SkillResources.index(dio, path, (json) async => json['version'] as int,
            cache: true);
    expect(await fetch(), 1);
    expect(await fetch(), 1);
    expect(hosts, ['file.zbwork.cn']);
    final prefs = await SharedPreferences.getInstance();
    final key = 'skill-index-v1.${CommunityResources.skillsBaseUrl}$path';
    final old = jsonDecode(prefs.getString(key)!) as Map;
    old['checked'] =
        DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    await prefs.setString(key, jsonEncode(old));
    checkTag = true;
    expect(await fetch(), 1);
    expect(await fetch(), 1);
    expect(hosts, ['file.zbwork.cn', 'file.zbwork.cn']);
  });

  test(
      'verified bytes survive new clients and concurrent requests, corrupt cache is reloaded',
      () async {
    final dir = await Directory.systemTemp.createTemp('ra-resource-cache-');
    addTearDown(() => dir.delete(recursive: true));
    final payload = [1, 5, 9];
    final hash = sha256.convert(payload).toString();
    final hosts = <String>[];
    Dio client() {
      final dio = SkillResources.client();
      dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
        hosts.add(r.uri.host);
        h.resolve(Response(
            requestOptions: r,
            statusCode: 200,
            data: ResponseBody.fromBytes(payload, 200)));
      }));
      return dio;
    }

    Future<List<int>> load() => SkillResources.bytes(
        client(), '${CommunityResources.skillsBaseUrl}packages/demo.zip', hash,
        group: 'packages', limit: 200, directory: dir);
    expect(await Future.wait([load(), load(), load()]),
        [payload, payload, payload]);
    expect(await load(), payload);
    expect(hosts, ['file.zbwork.cn']);
    await File('${dir.path}/$hash').writeAsBytes([0]);
    expect(await load(), payload);
    expect(hosts, ['file.zbwork.cn', 'file.zbwork.cn']);
  });

  test('bad downloads are rejected without a second origin', () async {
    final dir = await Directory.systemTemp.createTemp('ra-corrupt-');
    addTearDown(() => dir.delete(recursive: true));
    final dio = SkillResources.client();
    final hosts = <String>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      hosts.add(r.uri.host);
      h.resolve(Response(
          requestOptions: r,
          statusCode: 200,
          data: ResponseBody.fromBytes([99], 200)));
    }));
    await expectLater(
        SkillResources.bytes(
            dio,
            '${CommunityResources.skillsBaseUrl}packages/demo.zip',
            sha256.convert([1, 2]).toString(),
            group: 'packages',
            limit: 200,
            directory: dir),
        throwsFormatException);
    expect(hosts, ['file.zbwork.cn']);
    expect(dir.listSync(), isEmpty);
  });

  test('offline uses the old local index without contacting Pages', () async {
    SharedPreferences.setMockInitialValues({
      'community_skills_collection_v2.${CommunityResources.legacySkillsUrl}':
          '{"version":7}'
    });
    final dio = SkillResources.client();
    final hosts = <String>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (r, h) {
      hosts.add(r.uri.host);
      h.reject(DioException(requestOptions: r));
    }));
    expect(
        await SkillResources.index(
            dio, 'catalog/v1/skills.json', (d) async => d['version'] as int,
            cache: true),
        7);
    expect(hosts, ['file.zbwork.cn']);
    expect(
        CommunityResources.imageUrl(
            '${CommunityResources.legacySkillsUrl}assets/skills/icon.png'),
        '${CommunityResources.skillsBaseUrl}assets/skills/icon.png');
    expect(
        CommunityResources.imageUrl(
            '${CommunityResources.agentsBaseUrl}assets/avatar.png'),
        '${CommunityResources.agentsBaseUrl}assets/avatar.png');
  });
}
