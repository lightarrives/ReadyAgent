import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import '../../../config/skill_resources.dart';
import 'repository_example_bundle.dart';
import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';
import '../../../config/client_assets.dart';

/// 同一套模板由不同客户端剪出的示例视频。
class SkillTemplateVideo {
  const SkillTemplateVideo(
      {required this.maker,
      required this.asset,
      required this.name,
      required this.sha256});

  /// manifest 里的版本标识与显示名；不认识的版本不展示。
  static const makers = {'codex': 'Codex 版', 'claude_code': 'Claude Code 版'};
  final String maker;
  final String asset;
  final String name;
  final String sha256;
  String get label => makers[maker] ?? maker;
}

/// 一套可选模板：封面、专属提示词和示例视频一起切换。
class SkillTemplate {
  const SkillTemplate(
      {required this.code,
      required this.name,
      required this.prompt,
      required this.cover,
      required this.videos});
  final String code;
  final String name;
  final String prompt;
  final String cover;
  final List<SkillTemplateVideo> videos;
}

/// 技能自带的整套模板或组件，在弹层的「模板」「组件库」页列出。
class SkillLibraryItem {
  const SkillLibraryItem(
      {required this.id,
      required this.title,
      required this.group,
      required this.type,
      required this.description,
      required this.prompt,
      this.poster,
      this.video,
      this.sourceUrl,
      this.template,
      this.note});
  final String id;
  final String title;
  final String group;
  final String type;
  final String description;
  final String prompt;

  /// 官方预览图和预览视频，和其他示例文件一样放在示例目录，按摘要校验。
  final String? poster;
  final SkillTemplateVideo? video;
  final String? sourceUrl;

  /// 我们自己做过示例的条目，指向 [SkillExampleArtifact.templates] 里同代码的模板。
  final String? template;
  final String? note;

  static String? _asset(Map json, String key, String Function(String)? path,
      void Function(String, String)? register) {
    final name = json[key];
    if (name == null) return null;
    final digest = json['${key}_sha256'];
    if (name is! String ||
        digest is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('示例条目文件无效');
    }
    register?.call(name, digest);
    return path?.call(name) ?? name;
  }

  static String? link(dynamic value) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    return uri != null && uri.scheme == 'https' && uri.userInfo.isEmpty
        ? uri.toString()
        : null;
  }

  static SkillLibraryItem fromJson(Map json,
      {String Function(String name)? path,
      void Function(String name, String digest)? register}) {
    String text(String key) {
      final value = json[key];
      if (value is! String || value.trim().isEmpty) {
        throw const FormatException('示例条目无效');
      }
      return value;
    }

    return SkillLibraryItem(
        id: text('id'),
        title: text('title'),
        group: text('group'),
        type: text('type'),
        description:
            json['description'] is String ? json['description'] as String : '',
        prompt: text('prompt'),
        poster: _asset(json, 'poster', path, register),
        video: json['video'] == null
            ? null
            : SkillTemplateVideo(
                maker: 'official',
                asset: _asset(json, 'video', path, register)!,
                name: json['video'] as String,
                sha256: json['video_sha256'] as String),
        sourceUrl: link(json['source_url']),
        template:
            json['template'] is String ? json['template'] as String : null,
        note: json['note'] is String ? json['note'] as String : null);
  }
}

/// [kind] 为 `components` 时列在「组件库」页，为 `templates` 时就是这个技能的全部模板。
class SkillLibrary {
  const SkillLibrary(
      {required this.kind,
      required this.groups,
      required this.items,
      this.officialTemplateNote});
  final String kind;
  bool get isComponents => kind == 'components';
  final List<({String name, int count})> groups;
  final List<SkillLibraryItem> items;
  final String? officialTemplateNote;

  static void validate(dynamic value) {
    if (value is! Map ||
        !const {'components', 'templates'}.contains(value['kind']) ||
        value['items'] is! String ||
        value['total'] is! int ||
        value['groups'] is! List) {
      throw const FormatException('示例条目目录无效');
    }
  }

  static SkillLibrary parse(Map library, String body,
      {String Function(String name)? path,
      void Function(String name, String digest)? register}) {
    validate(library);
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['items'] is! List) {
      throw const FormatException('示例条目无效');
    }
    final items = [
      for (final item in decoded['items'] as List)
        SkillLibraryItem.fromJson(item as Map, path: path, register: register)
    ];
    if (items.length != library['total'] ||
        items.map((i) => i.id).toSet().length != items.length) {
      throw const FormatException('示例条目数量不符');
    }
    return SkillLibrary(
        kind: library['kind'] as String,
        groups: [
          for (final g in library['groups'] as List)
            (name: g['name'] as String, count: g['count'] as int)
        ],
        items: items,
        officialTemplateNote: library['official_template_note'] as String?);
  }
}

class SkillExampleArtifact {
  const SkillExampleArtifact(
      {required this.title,
      required this.prompt,
      required this.pages,
      required this.files,
      this.kind = 'ppt',
      this.templates = const [],
      this.library,
      this.bundle});
  final AssetBundle? bundle;
  final String title;

  /// 示例类型：`ppt`（默认）、`website` 或 `video`。决定预览方式、格式说明和下载按钮文案。
  final String kind;
  bool get isWebsite => kind == 'website';

  /// 视频示例按模板展示；没有模板时退回普通成品预览。
  bool get isVideo => kind == 'video' && templates.isNotEmpty;
  final List<SkillTemplate> templates;

  /// 技能的全部模板或组件；没有时弹层只放 [templates]。
  final SkillLibrary? library;
  String get downloadLabel => switch (kind) {
        'website' => '下载示例官网',
        'video' => '下载示例视频',
        _ => '下载示例PPT',
      };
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
      bool offlineFallback = true,
      bool published = false}) async {
    if (!published && !_kinds.containsKey(code)) {
      return null;
    }
    Map<String, dynamic> all;
    AssetBundle? source = bundle;
    var remote = false;
    if (bundle != null) {
      all = jsonDecode(await bundle.loadString(assetPath('manifest.json')))
          as Map<String, dynamic>;
    } else {
      dio ??= SkillResources.client();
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
          if (value['kind'] == 'video') {
            final templates = value['templates'];
            if (templates is! List || templates.isEmpty) {
              throw const FormatException('示例模板无效');
            }
            for (final template in templates) {
              if (template is! Map ||
                  template['code'] is! String ||
                  template['name'] is! String ||
                  template['prompt'] is! String ||
                  template['videos'] is! Map ||
                  (template['videos'] as Map).isEmpty) {
                throw const FormatException('示例模板无效');
              }
              add(template['cover'], template['cover_sha256']);
              for (final video in (template['videos'] as Map).values) {
                if (video is! Map || video['name'] is! String) {
                  throw const FormatException('示例模板无效');
                }
                add(video['asset'], video['sha256']);
              }
            }
            if (value['library'] != null) {
              SkillLibrary.validate(value['library']);
              add(value['library']['items'], value['library']['items_sha256']);
            }
          }
        }
        if (!manifest.containsKey(code)) throw const FormatException('示例未发布');
        return digests;
      }

      final result = await SkillResources.index(dio, 'examples/manifest.json',
          (manifest) async => (manifest: manifest, digests: validate(manifest)),
          cache: offlineFallback);
      all = result.manifest;
      source = RepositoryExampleBundle(dio, result.digests,
          cacheDirectory: cacheDirectory);
      remote = true;
    }
    String path(String name) => remote
        ? RepositoryExampleBundle.resourceUrl(dio!.options.baseUrl, name)
        : assetPath(name);
    final json = all[code] as Map<String, dynamic>?;
    if (json == null) return null;
    SkillLibrary? library;
    if (json['kind'] == 'video' && json['library'] is Map) {
      final meta = json['library'] as Map;
      final body = await (source ?? rootBundle)
          .loadString(path(meta['items'] as String), cache: false);
      final bundle = source;
      library = SkillLibrary.parse(meta, body,
          path: path,
          register: bundle is RepositoryExampleBundle
              ? (name, digest) => bundle.digests[
                  RepositoryExampleBundle.resourceUrl(
                      dio!.options.baseUrl, name)] = digest
              : null);
    }
    return SkillExampleArtifact(
      library: library,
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
      templates: [
        if (json['kind'] == 'video')
          for (final t in json['templates'] as List)
            SkillTemplate(
              code: t['code'] as String,
              name: t['name'] as String,
              prompt: t['prompt'] as String,
              cover: path(t['cover'] as String),
              videos: [
                for (final maker in SkillTemplateVideo.makers.keys)
                  if (t['videos'][maker] case final Map video)
                    SkillTemplateVideo(
                        maker: maker,
                        asset: path(video['asset'] as String),
                        name: video['name'] as String,
                        sha256: video['sha256'] as String)
              ],
            )
      ],
    );
  }

  Future<void> download(String format) async {
    final file = files[format];
    if (file == null) throw StateError('没有此格式的成品');
    await _save(file.asset, file.name, format);
  }

  Future<void> _save(String asset, String name, String format) async {
    final location =
        await getSaveLocation(suggestedName: name, acceptedTypeGroups: [
      XTypeGroup(label: format.toUpperCase(), extensions: [format])
    ]);
    if (location == null) return;
    final data = await (bundle ?? rootBundle).load(asset);
    await XFile.fromData(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            name: name)
        .saveTo(location.path);
  }
}
