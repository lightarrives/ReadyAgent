import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/pages/chat/widgets/file_preview/attachment_preview_loader.dart';
import 'package:readyagent_client/pages/chat/widgets/file_preview/attachment_preview_target.dart';
import 'package:readyagent_client/pages/chat/widgets/file_preview/preview_webview_environment.dart';

void main() {
  group('Desktop local video preview', () {
    late Directory directory;
    late AttachmentPreviewLoader loader;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('video-preview-');
      loader = AttachmentPreviewLoader();
    });
    tearDown(() async {
      loader.dispose();
      await directory.delete(recursive: true);
    });
    AttachmentPreviewTarget video(String url) =>
        AttachmentPreviewTarget(url: url, name: '成片.mp4', mime: 'video/mp4');

    test('large video opens by path or file URI without loading the bytes',
        () async {
      final file = File('${directory.path}/测评 100% #1.MP4');
      final handle = await file.open(mode: FileMode.write);
      const length = 45393569;
      await handle.truncate(length);
      await handle.close();
      for (final address in [file.path, file.uri.toString()]) {
        final result = await loader.localVideo(video(address));
        expect(result?.uri, file.uri);
        expect(result?.length, length);
      }
      if (Platform.isWindows) {
        expect(PreviewWebViewEnvironment.videoFileUrl,
            endsWith('/file_preview/video.html'));
        expect(PreviewWebViewEnvironment.viewerFileUrl,
            endsWith('/file_preview/viewer.html'));
      } else {
        expect(PreviewWebViewEnvironment.videoFileUrl, isNull);
        expect(PreviewWebViewEnvironment.viewerFileUrl, isNull);
      }
      expect(attachmentPreviewLimit('pdf'), 25 * 1024 * 1024);
      await expectLater(loader.read(video(file.path), 'pdf'), throwsStateError);
    });

    test(
        'never routes other documents, network paths or protected references to the player',
        () async {
      for (final url in [
        'https://example.org/media.mp4',
        'local-artifact://device/opaque',
        'file://server/share/secret.mp4',
        'file:///tmp/clip.mp4?query',
        'file:///tmp/clip.mp4#fragment',
        '//server/share/secret.mp4',
        '/api/message-files/test.mp4',
        '/tmp/example.html',
        r'\\server\share\secret.mp4',
        r'C:\example\content.html',
        r'C:\example\content.txt:video.mp4',
        'relative.mp4',
      ]) {
        expect(await loader.localVideo(video(url)), isNull);
      }
    });

    test('empty and missing videos show an error before loading the player',
        () async {
      final file = File('${directory.path}/missing.mp4');
      await expectLater(loader.localVideo(video(file.path)), throwsStateError);
      await file.create();
      await expectLater(loader.localVideo(video(file.path)), throwsStateError);
    });
  }, skip: !Platform.isWindows && !Platform.isMacOS);
}
