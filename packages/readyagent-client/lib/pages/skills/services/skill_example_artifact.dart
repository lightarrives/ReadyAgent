import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../config/community_resources.dart';
import 'repository_example_bundle.dart';
import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';
import '../../../config/client_assets.dart';

class SkillExampleArtifact {
  const SkillExampleArtifact(
      {required this.title,
      required this.prompt,
      required this.pages,
      required this.files,
      this.kind = 'ppt',
      this.bundle});
  final AssetBundle? bundle;
  final String title;

  /// 示例类型：`ppt`（默认）或 `website`。决定预览标题旁的格式说明和下载按钮文案。
  final String kind;
  bool get isWebsite => kind == 'website';
  String get downloadLabel => isWebsite ? '下载示例官网' : '下载示例PPT';
  String get formatLabel => files.keys.map((f) => f.toUpperCase()).join(' / ');
  final String prompt;
  final List<({String image, String thumbnail})> pages;
  final Map<String, ({String asset, String name})> files;
  static String assetPath(String name) =>
      ClientAssets.path('assets/skill_examples/$name');

  /// 有成品示例的技能及其示例类型。
  static const _kinds = {
    'baoyu-slide-deck': 'ppt',
    'dashi-ppt': 'ppt',
    'huashu-design': 'ppt',
    'gorden-ppt-skill': 'ppt',
    'ppt-master': 'ppt',
    'codex-ppt': 'ppt',
    'tech-site-motion': 'website',
  };

  /// 技能卡「使用」菜单里的示例下载文案；没有成品示例时为 null。
  static String? downloadLabelFor(String code) => switch (_kinds[code]) {
        'website' => '下载示例官网',
        'ppt' => '下载示例PPT',
        _ => null,
      };

  /// 菜单里一键下载的主文件：官网下载 ZIP，PPT 下载 PPTX。
  String get primaryFormat => files.containsKey(isWebsite ? 'zip' : 'pptx')
      ? (isWebsite ? 'zip' : 'pptx')
      : files.keys.first;

  static Future<SkillExampleArtifact?> load(String code,
      {AssetBundle? bundle,
      Dio? dio,
      Directory? cacheDirectory,
      bool offlineFallback = true}) async {
    if (!_kinds.containsKey(code)) {
      return null;
    }
    Map<String, dynamic> all;
    AssetBundle? source = bundle;
    var remote = false;
    if (bundle != null) {
      all = jsonDecode(await bundle.loadString(assetPath('manifest.json')))
          as Map<String, dynamic>;
    } else {
      dio ??= Dio(BaseOptions(
          baseUrl: CommunityResources.skillsBaseUrl,
          followRedirects: false,
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 15)));
      final key = 'skill_examples_v2.${dio.options.baseUrl}';
      Map<String, String> validate(Map<String, dynamic> manifest) {
        final digests = <String, String>{};
        void add(dynamic name, dynamic digest) {
          if (name is! String ||
              digest is! String ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
            throw const FormatException('示例文件摘要无效');
          }
          digests[RepositoryExampleBundle.resourceUrl(
              dio!.options.baseUrl, name)] = digest;
        }

        for (final value in manifest.values) {
          if (value is! Map ||
              value['title'] is! String ||
              value['prompt'] is! String ||
              value['pages'] is! List ||
              (value['pages'] as List).isEmpty ||
              value['files'] is! Map) {
            throw const FormatException('示例目录无效');
          }
          for (final page in value['pages']) {
            add(page['image'], page['image_sha256']);
            add(page['thumbnail'], page['thumbnail_sha256']);
          }
          for (final file in (value['files'] as Map).values) {
            add(file['asset'], file['sha256']);
          }
        }
        if (!manifest.containsKey(code)) throw const FormatException('示例未发布');
        return digests;
      }

      try {
        final response = await dio.get(CommunityResources.resolve(
            dio.options.baseUrl, 'examples/manifest.json'));
        all = Map<String, dynamic>.from(response.data as Map);
        final digests = validate(all);
        source = RepositoryExampleBundle(dio, digests,
            cacheDirectory: cacheDirectory);
        remote = true;
        try {
          await (await SharedPreferences.getInstance())
              .setString(key, jsonEncode(all));
        } catch (_) {}
      } catch (_) {
        if (!offlineFallback) rethrow;
        try {
          final raw = (await SharedPreferences.getInstance()).getString(key);
          if (raw == null) throw const FormatException('没有缓存');
          all = Map<String, dynamic>.from(jsonDecode(raw) as Map);
          source = RepositoryExampleBundle(dio, validate(all),
              cacheDirectory: cacheDirectory);
          remote = true;
        } catch (_) {
          all = jsonDecode(
                  await rootBundle.loadString(assetPath('manifest.json')))
              as Map<String, dynamic>;
        }
      }
    }
    String path(String name) => remote
        ? RepositoryExampleBundle.resourceUrl(dio!.options.baseUrl, name)
        : assetPath(name);
    final json = all[code] as Map<String, dynamic>?;
    if (json == null) return null;
    return SkillExampleArtifact(
      bundle: source,
      title: json['title'] as String,
      prompt: json['prompt'] as String,
      kind: json['kind'] is String ? json['kind'] as String : 'ppt',
      pages: [
        for (final p in json['pages'] as List)
          (
            image: path(p['image'] as String),
            thumbnail: path(p['thumbnail'] as String)
          )
      ],
      files: {
        for (final e in (json['files'] as Map<String, dynamic>).entries)
          e.key: (
            asset: path(e.value['asset'] as String),
            name: e.value['name'] as String
          )
      },
    );
  }

  Future<void> download(String format) async {
    final file = files[format];
    if (file == null) throw StateError('没有此格式的成品');
    final location =
        await getSaveLocation(suggestedName: file.name, acceptedTypeGroups: [
      XTypeGroup(label: format.toUpperCase(), extensions: [format])
    ]);
    if (location == null) return;
    final data = await (bundle ?? rootBundle).load(file.asset);
    await XFile.fromData(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            name: file.name)
        .saveTo(location.path);
  }
}
