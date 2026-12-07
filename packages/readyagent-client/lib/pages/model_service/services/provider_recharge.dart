import '../models/ai_provider_config.dart';
import '../models/catalog_entry.dart';

class ProviderRecharge {
  static Uri? webUrl(String? value) {
    final uri = Uri.tryParse(value?.trim() ?? '');
    if (uri == null ||
        !const {'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) return null;
    return uri;
  }

  static Uri? destination(
      AiProviderConfig provider, CatalogProviderEntry? entry,
      {String? balanceKind}) {
    if (provider.rechargeUrl.isNotEmpty) return webUrl(provider.rechargeUrl);
    final base = webUrl(provider.baseUrl);
    if (provider.catalogId == 'new-api') {
      if (base == null || base.hasQuery || base.hasFragment) return null;
      final prefix = base.path.replaceFirst(RegExp(r'/(?:v1/?)?$'), '');
      return base.replace(path: '$prefix/console/topup');
    }
    final official = webUrl(entry?.baseUrl);
    if (provider.baseUrl.isNotEmpty &&
        official != null &&
        base?.origin != official.origin) return null;
    if (entry?.planUrl != null && balanceKind?.contains('套餐') == true) {
      return webUrl(entry!.planUrl);
    }
    return webUrl(entry?.rechargeUrl);
  }
}
