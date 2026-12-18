import 'package:shared_preferences/shared_preferences.dart';

import '../models/local_coding_models.dart';

/// Only a confirmed "upgrade and switch" may finish a first-time CLI switch.
/// Store opaque revisions, never the key, URL, model, or original file.
class PendingCliSwitch {
  const PendingCliSwitch(this.profile, this.version, this.revision);

  final String profile;
  final String version;
  final String revision;

  static String _key(LocalCodingVendor vendor) =>
      'local_coding_pending_switch_v1_${vendor.cliTarget.id}';

  Future<void> save(LocalCodingVendor vendor) async {
    if (profile.isEmpty || version.isEmpty || revision.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key(vendor), [profile, version, revision]);
  }

  static Future<PendingCliSwitch?> load(LocalCodingVendor vendor) async {
    final prefs = await SharedPreferences.getInstance();
    final values = prefs.get(_key(vendor));
    if (values case [String profile, String version, String revision]) {
      if (profile.isNotEmpty && version.isNotEmpty && revision.isNotEmpty) {
        return PendingCliSwitch(profile, version, revision);
      }
    }
    return null;
  }

  static Future<void> clear(LocalCodingVendor vendor, {String? profile}) async {
    final prefs = await SharedPreferences.getInstance();
    final key = _key(vendor);
    final values = prefs.get(key);
    if (values is List && (profile == null || values.firstOrNull == profile)) {
      await prefs.remove(key);
    }
  }
}
