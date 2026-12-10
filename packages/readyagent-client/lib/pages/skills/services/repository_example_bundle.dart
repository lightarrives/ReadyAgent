import 'dart:io';
import '../../../config/skill_resources.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import '../../../config/community_resources.dart';

/// Same-origin, content-verified resources. Pages and downloads are fetched only
/// when requested; a large presentation never blocks opening the skill catalog.
class RepositoryExampleBundle extends CachingAssetBundle {
  RepositoryExampleBundle(this.dio, this.digests, {this.cacheDirectory});
  final Dio dio;
  final Map<String, String> digests;
  final Directory? cacheDirectory;
  final _pending = <String, Future<ByteData>>{};

  static String resourceUrl(String base, String name) {
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$').hasMatch(name) ||
        name.contains('..')) {
      throw const FormatException('示例文件路径无效');
    }
    return CommunityResources.resolve(base, 'examples/$name');
  }

  @override
  Future<ByteData> load(String key) => _pending.putIfAbsent(
      key,
      () => _load(key).whenComplete(() {
            _pending.remove(key);
          }));

  Future<ByteData> _load(String key) async {
    final digest = digests[key];
    // AssetImage consults the application asset manifest before loading a key.
    if (digest == null) {
      if (Uri.tryParse(key)?.hasScheme ?? false) {
        throw const FormatException('未登记的示例资源');
      }
      return rootBundle.load(key);
    }
    return ByteData.sublistView(await SkillResources.bytes(dio, key, digest,
        group: 'examples',
        limit: 100 * 1024 * 1024,
        directory: cacheDirectory));
  }
}
