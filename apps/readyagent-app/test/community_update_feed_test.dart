import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/services/app_update_service.dart';

const releases = 'https://github.com/lightarrives/ReadyAgent/releases';
const mirror = AppUpdateService.mirror;
const version = '1.0.7';
final signature = base64Encode(List.filled(64, 42));
final digest = 'a' * 64;

String feed(String artifact, {String? signed, String critical = ''}) => '''
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:shortVersionString>$version</sparkle:shortVersionString><sparkle:version>10702</sparkle:version>
$critical
<enclosure url="$artifact" length="512" sparkle:edSignature="${signed ?? signature}" />
</item></channel></rss>''';

String name(String target) {
  final parts = target.split('-');
  final extension = parts.first == 'windows' ? 'exe' : 'dmg';
  return 'ReadyAgent_${version}_${parts.first}_${parts.last}.$extension';
}

/// [mirrorStatus] 为 null 时国内清单正常返回；否则返回该状态码，客户端应回退到 GitHub。
Future<(AppUpdateInfo?, List<String>)> check(String target,
    {int status = 200,
    int? mirrorStatus,
    String installed = '10601',
    String? artifactOverride,
    String? signed,
    String critical = ''}) async {
  final parts = target.split('-');
  final requests = <String>[];
  final dio = Dio()
    ..interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      final url = request.uri.toString();
      requests.add(url);
      expect(request.headers.containsKey('Authorization'), isFalse);
      final fromMirror = url.startsWith(mirror);
      final code = fromMirror ? (mirrorStatus ?? status) : status;
      final artifact = artifactOverride ??
          (fromMirror
              ? '${mirror}v$version/$digest/${name(target)}'
              : '$releases/download/v$version/${name(target)}');
      if (code >= 500) {
        handler.reject(DioException(requestOptions: request));
        return;
      }
      handler.resolve(Response<String>(
          requestOptions: request,
          statusCode: code,
          data: feed(artifact, signed: signed, critical: critical)));
    }));
  final info = await AppUpdateService(dio: dio).fetchCommunityUpdate(
      platform: parts.first,
      arch: parts.last,
      currentVersion: '1.0.6',
      currentBuild: installed);
  return (info, requests);
}

void main() {
  for (final target in ['macos-arm64', 'macos-x64', 'windows-x64']) {
    test('$target reads the domestic feed first and downloads from the CDN',
        () async {
      final (info, requests) = await check(target);
      expect(requests.single,
          startsWith('${mirror}appcast-$target.xml?r='));
      expect(info!.isUpdateAvailable, isTrue);
      expect(info.isForced, isFalse);
      expect(info.latestBuildNumber, '10702');
      expect(info.downloadUrl, '${mirror}v$version/$digest/${name(target)}');
      expect(info.appcastUrl, '${mirror}appcast-$target.xml');
    });
  }

  test('falls back to GitHub when the domestic feed is missing or down',
      () async {
    for (final code in [404, 503]) {
      final (info, requests) = await check('macos-arm64', mirrorStatus: code);
      expect(requests.last,
          '$releases/latest/download/appcast-macos-arm64.xml');
      expect(info!.downloadUrl,
          '$releases/download/v$version/${name('macos-arm64')}');
      expect(info.appcastUrl,
          '$releases/download/v$version/appcast-macos-arm64.xml');
    }
  });

  test('unpublished platform, same build, and older build offer no update',
      () async {
    expect((await check('windows-x64', status: 404)).$1!.isUpdateAvailable,
        isFalse);
    for (final build in ['10702', '11000']) {
      expect(
          (await check('macos-arm64', installed: build)).$1!.isUpdateAvailable,
          isFalse);
    }
    expect((await check('windows-arm64')).$1, isNull);
  });

  test('rejects mismatched asset and missing Ed25519 signature', () async {
    await expectLater(
        check('macos-arm64',
            artifactOverride:
                '$releases/download/v$version/ReadyAgent_${version}_macos_x64.dmg'),
        throwsFormatException);
    await expectLater(
        check('macos-arm64',
            artifactOverride: 'https://evil.example.com/${name('macos-arm64')}'),
        throwsFormatException);
    await expectLater(check('macos-arm64', signed: ''), throwsFormatException);
  });

  test('critical update forces builds below the minimum only', () async {
    const minimum =
        '<sparkle:criticalUpdate sparkle:version="10650"></sparkle:criticalUpdate>';
    expect((await check('macos-arm64', critical: minimum)).$1!.isForced,
        isTrue);
    expect(
        (await check('macos-arm64', critical: minimum, installed: '10660'))
            .$1!
            .isForced,
        isFalse);
    // 已是最新版时不强制。
    expect(
        (await check('macos-arm64', critical: minimum, installed: '10702'))
            .$1!
            .isForced,
        isFalse);
    // 不写构建号：所有旧版都必须升级。
    expect(
        (await check('macos-arm64',
                critical: '<sparkle:criticalUpdate />', installed: '10660'))
            .$1!
            .isForced,
        isTrue);
  });
}
