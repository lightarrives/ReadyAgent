import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart';
import 'package:readyagent_client/config/client_assets.dart';
import 'package:dio/dio.dart';
import 'package:readyagent_client/config/community_resources.dart';
import '../../../config/skill_resources.dart';

/// Anonymous catalog client: intentionally has no session interceptors.
class CommunitySkillCatalog {
  CommunitySkillCatalog({Dio? dio, bool? offlineFallback})
      : _embedded = false,
        _offlineFallback = offlineFallback ?? dio == null,
        _dio = dio ?? SkillResources.client();

  /// Explicit offline snapshot for first-run fallback and deterministic tests.
  CommunitySkillCatalog.bundled()
      : _embedded = true,
        _offlineFallback = false,
        _dio = SkillResources.client();
  final bool _offlineFallback;
  final Dio _dio;
  final bool _embedded;

  final Map<String, Map<String, dynamic>> _bundles = {};

  Uri _bundleUri(String value) {
    final uri =
        Uri.parse(CommunityResources.resolve(_dio.options.baseUrl, value));
    final base = CommunityResources.origin(_dio.options.baseUrl);
    if (uri.origin != base.origin ||
        !uri.path.startsWith('${base.path}packages/')) {
      throw const FormatException('技能包下载来源无效');
    }
    return uri;
  }

  Future<({Uint8List bytes, String sha256})> downloadBundle(String uuid) async {
    if (!_bundles.containsKey(uuid)) await fetch();
    return _readBundle(_bundles[uuid]);
  }

  /// Pin the bytes to the publication selected in the gallery, even if the
  /// catalog changes between displaying the card and opening the workspace.
  Future<({Uint8List bytes, String sha256})> downloadItem(
      Map<String, dynamic> item) {
    if (item['bundle_url'] == null) {
      return downloadBundle(item['skill_uuid'] as String);
    }
    return _readBundle(item);
  }

  Future<({Uint8List bytes, String sha256})> _readBundle(
      Map<String, dynamic>? item) async {
    if (item == null ||
        item['bundle_url'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$')
            .hasMatch(item['bundle_sha256'] as String? ?? '')) {
      throw StateError('技能包未发布，请刷新技能广场后重试');
    }
    final url = _bundleUri(item['bundle_url'] as String).toString();
    final digest = item['bundle_sha256'] as String;
    final bytes = await SkillResources.bytes(_dio, url, digest,
        group: 'packages', limit: 200 * 1024 * 1024);
    return (bytes: bytes, sha256: digest);
  }

  Future<Map<String, dynamic>> _bundled() async =>
      _parse(jsonDecode(await rootBundle.loadString(
          ClientAssets.path('assets/community_skills/skills.json'))));

  Future<Map<String, dynamic>> fetch() async {
    if (_embedded) return _bundled();
    try {
      return await SkillResources.index(_dio, 'catalog/v1/skills.json', _parse,
          cache: _offlineFallback);
    } catch (_) {
      if (!_offlineFallback) rethrow;
      return _bundled();
    }
  }

  Future<String> _iconUrl(String icon) async {
    final base = CommunityResources.origin(_dio.options.baseUrl);
    final url = CommunityResources.resolve(_dio.options.baseUrl, icon);
    final uri = Uri.parse(url);
    final prefix = '${base.path}assets/skills/';
    if (uri.origin != base.origin || !uri.path.startsWith(prefix)) return url;
    final match = RegExp(r'^([a-f0-9]{64})/(skill-[a-z0-9-]+\.png)$')
        .firstMatch(uri.path.substring(prefix.length));
    if (match == null) return url;
    final asset = 'assets/images/${match[2]}';
    try {
      final data = await rootBundle.load(ClientAssets.path(asset));
      final bytes =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (sha256.convert(bytes).toString() == match[1]) return 'asset://$asset';
    } on FlutterError {
      // New icons may only be available from the published catalogue.
    }
    return url;
  }

  Future<Map<String, dynamic>> _parse(dynamic envelope) async {
    if (envelope is! Map ||
        envelope['format_version'] != 1 ||
        envelope['collection_version'] != 2 ||
        envelope['success'] != true ||
        envelope['data'] is! Map) {
      throw const FormatException('技能目录响应无效');
    }
    final data = Map<String, dynamic>.from(envelope['data'] as Map);
    if (data['items'] is! List ||
        data['categories'] is! List ||
        data['total'] != (data['items'] as List).length) {
      throw const FormatException('技能目录不完整');
    }
    final codes = <String>{};
    final items = <Map<String, dynamic>>[];
    for (final raw in data['items'] as List) {
      if (raw is! Map ||
          raw['code'] is! String ||
          (raw['code'] as String).isEmpty ||
          raw['skill_uuid'] is! String ||
          (raw['skill_uuid'] as String).isEmpty ||
          raw['name'] is! String ||
          !codes.add(raw['code'] as String)) {
        throw const FormatException('技能目录条目无效');
      }
      for (final field in [
        'description',
        'latest_version',
        'usage_example',
        'icon_url',
        'source'
      ]) {
        if (raw[field] != null && raw[field] is! String) {
          throw const FormatException('技能目录字段无效');
        }
      }
      // Keep the cached publication intact so future builds can resolve it again.
      final item = Map<String, dynamic>.from(raw);
      final icon = item['icon_url'] as String? ?? '';
      if (icon.isNotEmpty) item['icon_url'] = await _iconUrl(icon);
      items.add(item);
      for (final field in ['category_id', 'sort_order', 'install_count']) {
        if (raw[field] != null && raw[field] is! int) {
          throw const FormatException('技能目录数字字段无效');
        }
      }
    }
    for (final raw in data['categories'] as List) {
      if (raw is! Map ||
          raw['id'] is! int ||
          raw['code'] is! String ||
          raw['name'] is! String ||
          raw['sort_order'] is! int) {
        throw const FormatException('技能分类无效');
      }
    }
    data['items'] = items;
    _bundles.clear();
    for (final raw in data['items'] as List) {
      _bundles[raw['skill_uuid'] as String] =
          Map<String, dynamic>.from(raw as Map);
    }
    return data;
  }
}
