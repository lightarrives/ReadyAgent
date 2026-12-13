import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'community_resources.dart';

/// The two origins serve the same publication. Custom origins stay isolated.
class SkillResources {
  static Dio client() => Dio(BaseOptions(
        baseUrl: CommunityResources.skillsBaseUrl,
        followRedirects: false,
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 15),
      ));

  static Future<T> fromOrigins<T>(
      String url, Future<T> Function(String) read) async {
    try {
      return await read(url);
    } catch (_) {
      final fallback = CommunityResources.skillFallback(url);
      if (fallback == null) rethrow;
      return read(fallback);
    }
  }

  /// 目录地址每小时换一个参数。下载域名的 CDN 不遵守源站的 5 分钟缓存头，
  /// 同一个地址会一直返回旧目录；换了参数就会回源取最新的。本地缓存的键不带参数。
  static String fresh(String url, int now) {
    final uri = Uri.parse(url);
    return uri.replace(queryParameters: {
      ...uri.queryParameters,
      'r': '${now ~/ const Duration(hours: 1).inMilliseconds}'
    }).toString();
  }

  static Future<T> index<T>(
    Dio dio,
    String path,
    Future<T> Function(Map<String, dynamic>) parse, {
    required bool cache,
  }) async {
    final url = CommunityResources.resolve(dio.options.baseUrl, path);
    final key = 'skill-index-v1.$url';
    SharedPreferences? prefs;
    T? previous;
    Map<String, dynamic>? saved;
    String? etag;
    String? savedOrigin;
    int checked = 0;
    if (cache) {
      try {
        prefs = await SharedPreferences.getInstance();
        final record = jsonDecode(prefs.getString(key) ?? 'null');
        if (record == null && CommunityResources.skillFallback(url) != null) {
          final prefix = path == 'catalog/v1/skills.json'
              ? 'community_skills_collection_v2'
              : 'skill_examples_v2';
          final legacy =
              prefs.getString('$prefix.${CommunityResources.githubSkills}');
          if (legacy != null) {
            previous = await parse(
                Map<String, dynamic>.from(jsonDecode(legacy) as Map));
          }
        }
        if (record is Map) {
          saved = Map<String, dynamic>.from(record['data'] as Map);
          previous = await parse(saved);
          etag = record['etag'] as String?;
          savedOrigin = record['source'] as String?;
          checked = record['checked'] as int;
        }
      } catch (_) {
        previous = null;
      }
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (previous != null &&
        now >= checked &&
        now - checked < const Duration(days: 1).inMilliseconds) {
      return previous;
    }
    try {
      final data = await fromOrigins(url, (source) async {
        final conditional =
            saved != null && savedOrigin == source && etag != null;
        final response = await dio.get(fresh(source, now),
            options: Options(
                followRedirects: false,
                headers: conditional ? {'If-None-Match': etag} : null,
                validateStatus: (s) => s == 200 || (conditional && s == 304)));
        if (response.statusCode == 304 && conditional) {
          return (
            raw: saved,
            parsed: previous as T,
            source: source,
            etag: etag
          );
        }
        final body = response.data;
        final result = Map<String, dynamic>.from(
            (body is String ? jsonDecode(body) : body) as Map);
        return (
          raw: result,
          parsed: await parse(result),
          source: source,
          etag: response.headers.value('etag')
        );
      });
      if (prefs != null) {
        try {
          await prefs.setString(
              key,
              jsonEncode({
                'checked': now,
                'data': data.raw,
                'etag': data.etag,
                'source': data.source
              }));
        } catch (_) {}
      }
      return data.parsed;
    } catch (_) {
      if (previous == null) rethrow;
      return previous;
    }
  }

  static final _pending = <String, Future<Uint8List>>{};

  static Future<Uint8List> bytes(
    Dio dio,
    String url,
    String digest, {
    required String group,
    required int limit,
    Directory? directory,
  }) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('资源校验值无效');
    }
    try {
      directory ??= Directory(
          '${(await getApplicationSupportDirectory()).path}/community-resources/$group');
    } catch (_) {}
    final file = directory == null ? null : File('${directory.path}/$digest');
    final key = '${file?.absolute.path ?? url}:$digest';
    return _pending.putIfAbsent(
        key,
        () => _readBytes(dio, url, digest, file, limit).whenComplete(() {
              _pending.remove(key);
            }));
  }

  static Future<Uint8List> _readBytes(
      Dio dio, String url, String digest, File? file, int limit) async {
    if (file != null) {
      try {
        if (await file.length() <= limit) {
          final data = await file.readAsBytes();
          if (sha256.convert(data).toString() == digest) return data;
        }
      } on FileSystemException {/* Cache miss. */}
    }
    final data = await fromOrigins(url, (source) async {
      final response = await dio.get<ResponseBody>(source,
          options: Options(
            followRedirects: false,
            responseType: ResponseType.stream,
            receiveTimeout: const Duration(minutes: 2),
          ));
      if (response.statusCode != null && response.statusCode != 200) {
        await response.data!.stream.drain<void>();
        throw const FormatException('资源下载响应无效');
      }
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.data!.stream) {
        if (buffer.length + chunk.length > limit) {
          throw const FormatException('资源文件过大');
        }
        buffer.add(chunk);
      }
      final data = buffer.takeBytes();
      if (sha256.convert(data).toString() != digest) {
        throw const FormatException('资源文件校验失败');
      }
      return data;
    });
    if (file != null) {
      Directory? stage;
      try {
        await file.parent.create(recursive: true);
        stage = await file.parent.createTemp('.download-');
        final temp = File('${stage.path}/data');
        await temp.writeAsBytes(data, flush: true);
        await temp.rename(file.path);
      } on FileSystemException {
        /* A read-only cache can still serve this request. */
      } finally {
        if (stage != null && await stage.exists()) {
          await stage.delete(recursive: true);
        }
      }
    }
    return data;
  }
}
