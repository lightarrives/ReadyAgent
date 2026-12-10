import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:readyagent_client/pages/local_workspace/services/community_skill_catalog.dart';

/// Historical sample files remain test inputs on disk, outside the app bundle.
class SourceExampleAssets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    const prefix = 'packages/readyagent_client/assets/skill_examples/';
    if (!key.startsWith(prefix)) return rootBundle.load(key);
    final file = File(
        '../../packages/readyagent-client/assets/skill_examples/${key.substring(prefix.length)}');
    return ByteData.sublistView(file.readAsBytesSync());
  }
}

final sourceExamples = SourceExampleAssets();

class FixtureSkillCatalog extends CommunitySkillCatalog {
  FixtureSkillCatalog() : super.bundled();
  final dir =
      Directory('../../packages/readyagent-client/assets/community_skills');

  @override
  Future<Map<String, dynamic>> fetch() async =>
      jsonDecode(File('${dir.path}/catalog.json').readAsStringSync())
          as Map<String, dynamic>;

  @override
  Future<({Uint8List bytes, String sha256})> downloadBundle(String uuid) async {
    final item = ((await fetch())['items'] as List)
        .firstWhere((e) => e['skill_uuid'] == uuid);
    return (
      bytes: File('${dir.path}/${item['code']}.zip').readAsBytesSync(),
      sha256: item['bundle_sha256'] as String
    );
  }
}
