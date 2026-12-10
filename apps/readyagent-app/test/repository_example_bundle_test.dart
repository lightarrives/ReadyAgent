import 'skill_resource_fixtures.dart';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/pages/skills/services/repository_example_bundle.dart';
import 'package:readyagent_client/pages/skills/services/skill_example_artifact.dart';
import 'package:readyagent_client/pages/skills/widgets/skill_artifact_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('example paths reject absolute and traversal references', () {
    for (final name in [
      '../file.pdf',
      '/file.pdf',
      'https://other/file.pdf',
      '%2e%2e.pdf'
    ]) {
      expect(
          () => RepositoryExampleBundle.resourceUrl(
              'https://example.com/skills/', name),
          throwsFormatException);
    }
  });
  test('a failed cache rename removes its staging directory', () async {
    final cache = await Directory.systemTemp.createTemp('example-rename-');
    addTearDown(() => cache.delete(recursive: true));
    final bytes = [1, 2, 3];
    final digest = sha256.convert(bytes).toString();
    final occupied = await Directory('${cache.path}/$digest').create();
    final dio = Dio();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      handler.resolve(Response(
          requestOptions: options, data: ResponseBody.fromBytes(bytes, 200)));
    }));
    const url = 'https://example.com/skills/examples/test.webp';
    final bundle =
        RepositoryExampleBundle(dio, {url: digest}, cacheDirectory: cache);
    expect((await bundle.load(url)).buffer.asUint8List(), bytes);
    expect(await occupied.exists(), isTrue);
    expect(await cache.list().length, 1);
  });
  testWidgets(
      'existing preview renders repository bytes and rejects corrupt refresh',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final original = (await tester.runAsync(() =>
        SkillExampleArtifact.load('baoyu-slide-deck', bundle: sourceExamples)))!;
    final local = await sourceExamples.load(original.pages.first.image);
    final bytes =
        local.buffer.asUint8List(local.offsetInBytes, local.lengthInBytes);
    final digest = sha256.convert(bytes).toString();
    final cache = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('example-bundle-')))!;
    addTearDown(() => cache.delete(recursive: true));
    final dio = Dio();
    var requests = 0;
    var corrupt = false;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      requests++;
      handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          data: ResponseBody.fromBytes(corrupt ? [0, 1, 2] : bytes, 200)));
    }));
    const url = 'https://example.com/skills/examples/repository-test.webp';
    final bundle =
        RepositoryExampleBundle(dio, {url: digest}, cacheDirectory: cache);
    final artifact = SkillExampleArtifact(
        title: original.title,
        prompt: original.prompt,
        bundle: bundle,
        pages: [(image: url, thumbnail: url)],
        files: {});
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(SizedBox).last);
    await tester.runAsync(() async {
      final first = bundle.load(url);
      final thumbnail = bundle.load(url);
      expect(identical(first, thumbnail), isTrue);
      await Future.wait([first, thumbnail]);
      await precacheImage(AssetImage(url, bundle: bundle), context,
          onError: (error, stack) => fail('预览解码失败: $error'));
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SkillArtifactPreview(artifact: artifact))));
    await tester.pumpAndSettle();
    expect(
        tester
            .widgetList<RawImage>(find.byType(RawImage))
            .where((image) => image.image != null),
        isNotEmpty);
    expect(find.text('此页预览加载失败，请下载示例PPT查看'), findsNothing);
    expect(tester.takeException(), isNull);
    final previous = requests;
    await tester.runAsync(() async {
      expect((await bundle.load(url)).lengthInBytes, bytes.length);
    });
    expect(requests, previous);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await File('${cache.path}/$digest').writeAsBytes([7]);
      corrupt = true;
      await expectLater(bundle.load(url), throwsA(anything));
      expect(await File('${cache.path}/$digest').readAsBytes(), [7]);
      expect(await cache.list().length, 1);
    });
  });
}
