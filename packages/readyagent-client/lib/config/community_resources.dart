/// Anonymous official resource publication; never falls back to a Bus host.
class CommunityResources {
  static const defaultSkillsUrl = 'https://file.zbwork.cn/readyagent/skills/';
  static const skillsBaseUrl = String.fromEnvironment(
      'COMMUNITY_SKILLS_BASE_URL',
      defaultValue: defaultSkillsUrl);
  // Only for migrating existing cached records and icon URLs.
  static const legacySkillsUrl = 'https://lightarrives.github.io/skills/';

  static const defaultAgentsUrl = 'https://file.zbwork.cn/readyagent/agents/';
  static const agentsBaseUrl = String.fromEnvironment(
      'COMMUNITY_AGENTS_BASE_URL',
      defaultValue: defaultAgentsUrl);
  static const legacyAgentsUrl = 'https://lightarrives.github.io/agents/';

  /// 目录地址每小时换一个参数。下载域名的 CDN 不遵守源站的 5 分钟缓存头，
  /// 同一个地址会一直返回旧目录；换了参数就会回源取最新的。本地缓存的键不带参数。
  static String freshIndex(String url, int now) {
    final uri = Uri.parse(url);
    return uri.replace(queryParameters: {
      ...uri.queryParameters,
      'r': '${now ~/ const Duration(hours: 1).inMilliseconds}'
    }).toString();
  }

  static Uri origin(String base) =>
      Uri.parse(base.endsWith('/') ? base : '$base/');
  static String resolve(String base, String path) {
    final uri = origin(base).resolve(path);
    if (uri.userInfo.isNotEmpty ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                ['localhost', '127.0.0.1', '::1'].contains(uri.host)))) {
      throw const FormatException('官方资源地址无效');
    }
    return uri.toString();
  }

  static bool isOfficialImage(String url) {
    final uri = Uri.tryParse(imageUrl(url));
    if (uri == null || !['https', 'http'].contains(uri.scheme)) return false;
    return [skillsBaseUrl, agentsBaseUrl].any((url) {
      final base = origin(url);
      return uri.origin == base.origin &&
          uri.path.startsWith('${base.path}assets/');
    });
  }

  /// Old saved official employees/conversations retain content-addressed avatars.
  static String imageUrl(String url) {
    if (url.startsWith('${legacyAgentsUrl}assets/')) {
      return resolve(agentsBaseUrl, url.substring(legacyAgentsUrl.length));
    }
    if (url.startsWith('${legacySkillsUrl}assets/')) {
      return resolve(skillsBaseUrl, url.substring(legacySkillsUrl.length));
    }
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final match = RegExp(
            r'^/api/public/v1/(agents|skills)/[^/]+/(avatar|icon)/([a-f0-9]{64}\.(?:png|jpg|jpeg|webp|svg))$')
        .firstMatch(uri.path);
    if (match == null) return url;
    return resolve(match[1] == 'agents' ? agentsBaseUrl : skillsBaseUrl,
        'assets/${match[1]}/${match[3]}');
  }
}
