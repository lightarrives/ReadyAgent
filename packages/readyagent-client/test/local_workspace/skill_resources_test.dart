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

  test('indexes are reused for a day and revalidated against the same origin',
      () async {
    SharedPreferences.setMockInitialValues({});
    const path = 'catalog/v1/skills.json';
    final dio = SkillResources.client();
    final hosts = <String>[];
    var checkTag = false;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (req, handler) {
      hosts.add(req.uri.host);
      if (req.uri.host == 'file.zbwork.cn') {
        expect(req.headers['If-None-Match'], isNull);
        return handler.reject(DioException(requestOptions: req));
      }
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
    expect(hosts, ['file.zbwork.cn', 'lightarrives.github.io']);
    final prefs = await SharedPreferences.getInstance();
    final key = 'skill-index-v1.${CommunityResources.skillsBaseUrl}$path';
    final old = jsonDecode(prefs.getString(key)!) as Map;
    old['checked'] =
        DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    await prefs.setString(key, jsonEncode(old));
    checkTag = true;
    expect(await fetch(), 1);
    expect(await fetch(), 1);
    expect(hosts.length, 4);
  });

  test(
      'verified bytes survive new clients and concurrent requests, corrupt primary falls back',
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
            data: ResponseBody.fromBytes(
                r.uri.host == 'file.zbwork.cn' ? [99] : payload, 200)));
      }));
      return dio;
    }

    Future<List<int>> load() => SkillResources.bytes(
        client(), '${CommunityResources.skillsBaseUrl}packages/demo.zip', hash,
        group: 'packages', limit: 200, directory: dir);
    expect(await Future.wait([load(), load(), load()]),
        [payload, payload, payload]);
    expect(await load(), payload);
    expect(hosts, ['file.zbwork.cn', 'lightarrives.github.io']);
    await File('${dir.path}/$hash').writeAsBytes([0]);
    expect(await load(), payload);
    expect(hosts.length, 4);
  });
}
