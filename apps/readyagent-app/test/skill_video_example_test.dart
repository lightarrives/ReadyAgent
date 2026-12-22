import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/config/community_resources.dart';
import 'package:readyagent_client/pages/skills/services/repository_example_bundle.dart';
import 'package:readyagent_client/pages/skills/services/skill_example_artifact.dart';
import 'package:readyagent_client/pages/skills/services/skill_video_file.dart';
import 'package:readyagent_client/pages/skills/widgets/skill_example_library.dart';
import 'package:readyagent_client/pages/skills/widgets/skill_example_sheet.dart';
import 'package:readyagent_client/pages/skills/widgets/skill_video_preview.dart';

import 'skill_gallery_actions_test.dart' show exampleSkill;

SkillTemplate _template(String name, List<String> makers) => SkillTemplate(
        code: name,
        name: name,
        prompt: '$name 的提示词',
        cover: 'missing.webp',
        videos: [
          for (final maker in makers)
            SkillTemplateVideo(
                maker: maker,
                asset: '$name-$maker.mp4',
                name: '$name-$maker.mp4',
                sha256: '0' * 64)
        ]);

SkillExampleArtifact _artifact() => SkillExampleArtifact(
        title: 'AI剪口播',
        prompt: '左人右板书 的提示词',
        kind: 'video',
        pages: const [],
        files: const {},
        templates: [
          _template('左人右板书', ['codex', 'claude_code']),
          _template('人像加侧卡', ['codex']),
          _template('左人右对话', ['codex', 'claude_code']),
        ]);

SkillLibraryItem _item(String id, String title, String group,
        {String? video, String? template, String description = ''}) =>
    SkillLibraryItem(
        id: id,
        title: title,
        group: group,
        type: '组件',
        description: description,
        prompt: '$title 的提示词',
        video: video == null
            ? null
            : SkillTemplateVideo(
                maker: 'official', asset: video, name: video, sha256: '0' * 64),
        template: template);

SkillExampleArtifact _componentArtifact() => SkillExampleArtifact(
    title: 'AI剪口播',
    prompt: '左人右板书 的提示词',
    kind: 'video',
    pages: const [],
    files: const {},
    templates: [
      _template('左人右板书', ['codex', 'claude_code'])
    ],
    library: SkillLibrary(kind: 'components', groups: const [
      (name: '内容交接', count: 2),
      (name: '数值与图表', count: 1)
    ], items: [
      _item('T12k', '翻页序号', '内容交接',
          video: 'fredtalk-lib-T12k-preview.mp4', description: '序号翻到下一章'),
      _item('T12l', '黑圆扩散', '内容交接'),
      _item('T15e', '折线走势', '数值与图表'),
    ]));

SkillExampleArtifact _templateLibrary() => SkillExampleArtifact(
    title: 'AI剪口播',
    prompt: '甲',
    kind: 'video',
    pages: const [],
    files: const {},
    templates: [
      _template('分屏', ['codex'])
    ],
    library: SkillLibrary(kind: 'templates', groups: const [
      (name: '剪辑风格', count: 2)
    ], items: [
      _item('split-proof', '上下分屏证据卡', '剪辑风格', template: '分屏'),
      _item('bold-bounce', '大字弹跳', '剪辑风格'),
    ]));

Map<String, dynamic> _manifest(String digest) => {
      'fredtalk': {
        'title': 'AI剪口播',
        'kind': 'video',
        'prompt': '甲',
        'pages': [
          {
            'image': 'c.webp',
            'image_sha256': digest,
            'thumbnail': 'c.webp',
            'thumbnail_sha256': digest
          }
        ],
        'files': {
          'mp4': {'asset': 'a.mp4', 'name': 'a.mp4', 'sha256': digest}
        },
        'templates': [
          {
            'code': 'a',
            'name': '左人右板书',
            'prompt': '甲',
            'cover': 'c.webp',
            'cover_sha256': digest,
            'videos': {
              'claude_code': {
                'asset': 'b.mp4',
                'name': 'b.mp4',
                'sha256': digest
              },
              'codex': {'asset': 'a.mp4', 'name': 'a.mp4', 'sha256': digest},
              'future': {'asset': 'x.mp4', 'name': 'x.mp4', 'sha256': digest},
            }
          }
        ]
      }
    };

Future<SkillExampleArtifact?> _load(Map<String, dynamic> manifest) {
  final dio = Dio(BaseOptions(baseUrl: 'https://example.com/skills/'));
  dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) => handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          data: jsonDecode(jsonEncode(manifest))))));
  return SkillExampleArtifact.load('fredtalk',
      dio: dio, offlineFallback: false, published: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('video manifest loads templates and rejects broken ones', () async {
    final digest = 'a' * 64;
    final artifact = (await _load(_manifest(digest)))!;
    expect(artifact.isVideo, isTrue);
    expect(artifact.downloadLabel, '下载示例视频');
    expect(artifact.primaryFormat, 'mp4');
    final template = artifact.templates.single;
    expect(template.videos.map((v) => v.label), ['Codex 版', 'Claude Code 版']);
    expect(template.cover, 'https://example.com/skills/examples/c.webp');
    expect((artifact.bundle as RepositoryExampleBundle).digests,
        containsPair(template.videos.last.asset, digest));

    void breaks(void Function(Map template) change) {
      final manifest = _manifest(digest);
      change((manifest['fredtalk']['templates'] as List).first as Map);
      expect(_load(manifest), throwsFormatException);
    }

    breaks((t) => t['cover_sha256'] = 'nope');
    breaks((t) => t['videos'] = {});
    breaks((t) => t.remove('prompt'));
    breaks((t) => t['videos']['codex']['asset'] = '../secret.mp4');
  });

  test('library items load by digest and register their preview files',
      () async {
    final body = utf8.encode(jsonEncode({
      'items': [
        {
          'id': 'T12k',
          'title': '翻页序号',
          'group': '内容交接',
          'type': '组件',
          'prompt': '用 T12k',
          'video': 'fredtalk-lib-T12k-preview.mp4',
          'video_sha256': 'b' * 64,
          'poster': 'fredtalk-lib-T12k-poster.jpg',
          'poster_sha256': 'c' * 64
        }
      ]
    }));
    final digest = sha256.convert(body).toString();
    final manifest = _manifest('a' * 64);
    manifest['fredtalk']['library'] = {
      'kind': 'components',
      'total': 1,
      'groups': [
        {'name': '内容交接', 'count': 1}
      ],
      'items': 'fredtalk-library.json',
      'items_sha256': digest
    };
    final dio = Dio(BaseOptions(baseUrl: 'https://example.com/skills/'));
    dio.interceptors.add(InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(Response(
            requestOptions: options,
            statusCode: 200,
            data: options.path.endsWith('library.json')
                ? ResponseBody.fromBytes(body, 200)
                : jsonDecode(jsonEncode(manifest))))));
    final cache = await Directory.systemTemp.createTemp('example-library-');
    addTearDown(() => cache.delete(recursive: true));
    final artifact = (await SkillExampleArtifact.load('fredtalk',
        dio: dio,
        offlineFallback: false,
        published: true,
        cacheDirectory: cache))!;
    final item = artifact.library!.items.single;
    expect(artifact.library!.isComponents, isTrue);
    final digests = (artifact.bundle as RepositoryExampleBundle).digests;
    expect(item.video!.asset,
        'https://example.com/skills/examples/fredtalk-lib-T12k-preview.mp4');
    expect(digests, containsPair(item.video!.asset, 'b' * 64));
    expect(digests, containsPair(item.poster, 'c' * 64));

    manifest['fredtalk']['library']['items_sha256'] = 'nope';
    expect(
        SkillExampleArtifact.load('fredtalk',
            dio: dio, offlineFallback: false, published: true),
        throwsFormatException);
  });

  test('index requests change every hour to get past the CDN cache', () {
    const url =
        'https://file.zbwork.cn/readyagent/skills/catalog/v1/skills.json';
    final hour = const Duration(hours: 1).inMilliseconds;
    expect(CommunityResources.freshIndex(url, hour * 5 + 10), '$url?r=5');
    expect(CommunityResources.freshIndex(url, hour * 5 + 20), '$url?r=5');
    expect(CommunityResources.freshIndex(url, hour * 6), '$url?r=6');
  });

  test('playable copy is keyed by digest and reused', () async {
    final directory = await Directory.systemTemp.createTemp('example-video-');
    addTearDown(() => directory.delete(recursive: true));
    final bytes = utf8.encode('video');
    final digest = sha256.convert(bytes).toString();
    final video = SkillTemplateVideo(
        maker: 'codex', asset: 'a.mp4', name: 'a.mp4', sha256: digest);
    final bundle = _BytesBundle(Uint8List.fromList(bytes));
    for (var i = 0; i < 2; i++) {
      final file = await SkillVideoFile.prepare(video, bundle,
          background: 0xff1c2030, directory: directory);
      final html = await file.page.readAsString();
      expect(html, contains('src="$digest.mp4'));
      expect(html, contains('background:#1c2030'));
      expect(html, isNot(contains('background:transparent')));
    }
    final names = directory.listSync().map((f) => f.uri.pathSegments.last);
    expect(names.toSet(), {'$digest.mp4', '$digest.html'});
    expect(File('${directory.path}/$digest.mp4').readAsBytesSync(), bytes);
    expect(
        SkillVideoFile.prepare(
            const SkillTemplateVideo(
                maker: 'codex', asset: 'a', name: 'a', sha256: '../x'),
            bundle,
            background: 0xff1c2030,
            directory: directory),
        throwsFormatException);
  });

  testWidgets('choosing a template switches video, prompt and filled text',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final size in [
      const Size(1240, 860),
      const Size(820, 544),
      const Size(486, 640)
    ]) {
      await tester.binding.setSurfaceSize(size);
      final fills = <(bool, String)>[];
      await tester.pumpWidget(MaterialApp(
          key: ValueKey(size),
          home: Scaffold(
              body: SkillExampleSheet(
                  skill: exampleSkill(),
                  artifact: _artifact(),
                  videoBuilder: (t, v) => Text('播放 ${v.asset}'),
                  onClose: () {},
                  onFill: (replace, prompt) async =>
                      fills.add((replace, prompt))))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getCenter(find.byTooltip('关闭')).dx,
          greaterThan(size.width - 50));
      // 没有组件库时只有「模板」一页。
      expect(find.text('模板 3'), findsOneWidget);
      expect(find.textContaining('组件库'), findsNothing);
      expect(find.text('播放 左人右板书-codex.mp4'), findsOneWidget);
      await tester.ensureVisible(find.text('Claude Code 版'));
      await tester.tap(find.text('Claude Code 版'));
      await tester.pumpAndSettle();
      expect(find.text('播放 左人右板书-claude_code.mp4'), findsOneWidget);

      // 这套没有 Claude Code 版：只显示有的版本。
      await tester.ensureVisible(find.bySemanticsLabel('模板 人像加侧卡'));
      await tester.tap(find.bySemanticsLabel('模板 人像加侧卡'));
      await tester.pumpAndSettle();
      expect(find.text('播放 人像加侧卡-codex.mp4'), findsOneWidget);
      expect(find.text('Claude Code 版'), findsNothing);
      expect(find.text('人像加侧卡 的提示词'), findsOneWidget);

      // 换回有的模板时保持之前选的版本。
      await tester.ensureVisible(find.bySemanticsLabel('模板 左人右对话'));
      await tester.tap(find.bySemanticsLabel('模板 左人右对话'));
      await tester.pumpAndSettle();
      expect(find.text('播放 左人右对话-claude_code.mp4'), findsOneWidget);
      expect(find.text('用这套模板').hitTestable(), findsOneWidget);
      await tester.tap(find.text('用这套模板'));
      await tester.pumpAndSettle();
      expect(fills, [(false, '左人右对话 的提示词')]);

      await tester.tap(find.byTooltip('全屏'));
      await tester.pumpAndSettle();
      expect(find.text('播放 左人右对话-claude_code.mp4'), findsOneWidget);
      await tester.tap(find.text('退出全屏'));
      await tester.pumpAndSettle();
      expect(find.text('播放 左人右对话-claude_code.mp4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('long prompt, list scroll and draft menu keep the action pinned',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const size = Size(820, 544);
    await tester.binding.setSurfaceSize(size);
    final prompt = '剪成横屏口播。\n' * 120;
    final fills = <(bool, String)>[];
    final artifact = _artifact();
    final template = artifact.templates.first;
    final many = SkillExampleArtifact(
        title: artifact.title,
        prompt: prompt,
        kind: 'video',
        pages: const [],
        files: const {},
        templates: List.generate(
            32,
            (i) => SkillTemplate(
                code: 't$i',
                name: '剪辑模板 $i',
                cover: template.cover,
                videos: template.videos,
                prompt: '$i $prompt')));
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
            body: SkillExampleSheet(
                skill: exampleSkill(),
                artifact: many,
                hasDraft: true,
                videoBuilder: (_, v) => Text('播放 ${v.asset}'),
                onClose: () {},
                onFill: (replace, text) async => fills.add((replace, text))))));
    await tester.pumpAndSettle();
    final action = find.text('用这套模板').hitTestable();
    final rect = tester.getRect(find.widgetWithText(FilledButton, '用这套模板'));
    expect(rect.right, greaterThan(size.width - 30));
    expect(rect.bottom, greaterThan(size.height - 20));
    expect(action, findsOneWidget);
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    await tester.drag(
        find.byType(SingleChildScrollView).last, const Offset(0, -220));
    await tester.drag(find.byType(SkillExampleList), const Offset(0, -560));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.widgetWithText(FilledButton, '用这套模板')), rect);
    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.tap(find.text('追加到草稿'));
    await tester.pumpAndSettle();
    expect(fills, [(false, '0 $prompt')]);
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(action, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'desktop-only skill hands the selected template prompt to Codex or Claude Code',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1240, 860));
    final handed = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SkillExampleSheet(
                skill: exampleSkill(),
                artifact: _artifact(),
                videoBuilder: (t, v) => Text('播放 ${v.asset}'),
                onClose: () {},
                onFill: (replace, prompt) async => fail('不应在 ReadyAgent 内使用'),
                desktopOnlyNote: '请在 Codex 或 Claude Code 桌面端使用',
                onUseInCodex: (prompt) async => handed.add('codex:$prompt'),
                onUseInClaudeCode: (prompt) async =>
                    handed.add('claude:$prompt')))));
    await tester.pumpAndSettle();
    expect(find.text('用这套模板'), findsNothing);
    expect(find.text('请在 Codex 或 Claude Code 桌面端使用'), findsOneWidget);
    await tester.ensureVisible(find.bySemanticsLabel('模板 人像加侧卡'));
    await tester.tap(find.bySemanticsLabel('模板 人像加侧卡'));
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(820, 544));
    await tester.pumpAndSettle();
    expect(find.text('在 Codex 中使用').hitTestable(), findsOneWidget);
    expect(find.text('在 Claude Code 中使用').hitTestable(), findsOneWidget);
    await tester.tap(find.text('在 Codex 中使用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('在 Claude Code 中使用'));
    await tester.pumpAndSettle();
    expect(handed, ['codex:人像加侧卡 的提示词', 'claude:人像加侧卡 的提示词']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'component page filters by group and search, fills component prompt',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1240, 860));
    final fills = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SkillExampleSheet(
                skill: exampleSkill(),
                artifact: _componentArtifact(),
                videoBuilder: (t, v) => Text('播放 ${v.asset}'),
                previewBuilder: (url) => Text('官方预览 $url'),
                onClose: () {},
                onFill: (_, prompt) async => fills.add(prompt)))));
    await tester.pumpAndSettle();
    expect(find.text('模板 1'), findsOneWidget);
    await tester.tap(find.text('组件库 3'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('^组件 ')), findsNWidgets(3));
    expect(find.text('官方预览 fredtalk-lib-T12k-preview.mp4'), findsOneWidget);
    expect(find.textContaining('序号翻到下一章'), findsOneWidget);

    await tester.tap(find.byTooltip('筛选分类'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部 3'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('数值与图表 1'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('^组件 ')), findsOneWidget);
    await tester.tap(find.text('数值与图表 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部 3'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '黑圆');
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('^组件 ')), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('组件 黑圆扩散'));
    await tester.pumpAndSettle();
    // 没有官方预览：显示占位，不报错。
    expect(find.text('暂无官方预览'), findsWidgets);
    await tester.binding.setSurfaceSize(const Size(480, 560));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '黑圆');
    expect(find.bySemanticsLabel(RegExp('^组件 ')), findsOneWidget);
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(find.text('使用这个组件').hitTestable(), findsOneWidget);
    await tester.tap(find.text('使用这个组件'));
    await tester.pumpAndSettle();
    expect(fills, ['黑圆扩散 的提示词']);

    await tester.enterText(find.byType(TextField), '没有这个');
    await tester.pumpAndSettle();
    expect(find.text('没有找到符合条件的条目'), findsOneWidget);
    await tester.tap(find.text('模板 1'));
    await tester.pumpAndSettle();
    expect(find.text('用这套模板').hitTestable(), findsOneWidget);
    await tester.tap(find.text('组件库 3'));
    await tester.pumpAndSettle();
    expect(find.text('黑圆扩散 的提示词'), findsOneWidget);
    expect(find.text('展开'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('template library shows all styles in one list', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1240, 860));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SkillExampleSheet(
                skill: exampleSkill(),
                artifact: _templateLibrary(),
                videoBuilder: (t, v) => Text('播放 ${v.asset}'),
                onClose: () {},
                onFill: (_, __) async {}))));
    await tester.pumpAndSettle();
    expect(find.text('模板 2'), findsOneWidget);
    expect(find.textContaining('组件库'), findsNothing);
    expect(find.textContaining('实测'), findsNothing);
    // 我们做过示例的条目播我们的视频。
    expect(find.text('播放 分屏-codex.mp4'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('模板 大字弹跳'));
    await tester.pumpAndSettle();
    expect(find.text('示例视频制作中'), findsWidgets);
    expect(find.text('大字弹跳 的提示词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('video preview offers no download', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(900, 600));
    final artifact = _artifact();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SkillVideoPreview(
                artifact: artifact,
                entry: SkillExampleEntry.templates(artifact).first,
                videoBuilder: (_, v) => Text('播放 ${v.asset}')))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude Code 版'));
    await tester.pumpAndSettle();
    expect(find.textContaining('claude_code'), findsOneWidget);
    expect(find.textContaining('下载'), findsNothing);
  });
}

class _BytesBundle extends CachingAssetBundle {
  _BytesBundle(this.bytes);
  final Uint8List bytes;
  @override
  Future<ByteData> load(String key) async => ByteData.sublistView(bytes);
}
