import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/local_coding_tools/models/local_coding_models.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_bridge_client.dart';
import 'package:readyagent_client/pages/model_service/models/ai_endpoint_type.dart';
import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/model_service/services/model_modality_classifier.dart';
import 'package:readyagent_client/pages/model_service/services/model_service_store.dart';

class LocalCodingServiceSelectionException implements Exception {
  const LocalCodingServiceSelectionException(this.message);
  final String message;
}

bool localCodingServiceAvailable(
    LocalCodingVendor vendor, ModelCatalog catalog, AiProviderConfig provider) {
  final protocol = vendor == LocalCodingVendor.codex
      ? AiEndpointType.openaiCompatible
      : AiEndpointType.anthropicMessages;
  final url = catalog.localToolBaseUrlFor(provider, protocol);
  final uri = Uri.tryParse(url ?? '');
  final local = ['localhost', '127.0.0.1', '::1'].contains(uri?.host);
  return provider.enabled &&
      provider.keyVerified &&
      provider.customHeaders.isEmpty &&
      uri != null &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment &&
      (uri.scheme == 'https' || uri.scheme == 'http' && local) &&
      provider.models.any((m) =>
          m.enabled &&
          m.modelId.isNotEmpty &&
          classifyModelId(m.modelId) == ModelModality.text);
}

final _claudeModelId = RegExp(
    r'(?:^|/)(?:(?:(?:us|eu|apac|global)\.)?anthropic\.)?(?:claude-[^/]+|sonnet|haiku|opus|fable)$',
    caseSensitive: false);

/// Codex uses these enabled text models for endpoints without model discovery.
/// Claude Desktop accepts Claude model IDs for the BeeBridge picker.
List<String>? localCodingDesktopModels(
    LocalCodingVendor vendor, AiProviderConfig provider, String selected) {
  final claude = vendor == LocalCodingVendor.claude;
  if (!claude && vendor != LocalCodingVendor.codex) return null;
  final ids = {
    for (final model in provider.models)
      if (model.enabled && model.modelId.isNotEmpty &&
          (!claude || _claudeModelId.hasMatch(model.modelId)) &&
          classifyModelId(model.modelId) == ModelModality.text)
        model.modelId,
  };
  if (ids.isEmpty) return null;
  return [if (ids.remove(selected)) selected, ...ids];
}

/// Prepare credentials from the selected service without a second picker.
/// Retain its previously selected model, otherwise use its first enabled text model.
Future<String> prepareLocalCodingService({
  required LocalCodingVendor vendor,
  required String providerId,
  required ModelServiceStore store,
  required LocalCodingBridgeSessionFactory sessionFactory,
}) async {
  final providers = await store.loadProviders();
  final provider =
      providers.where((p) => p.id == providerId && p.enabled).firstOrNull;
  if (provider == null) {
    throw const LocalCodingServiceSelectionException('该模型服务已停用或删除，请重新选择');
  }
  final catalog = await const ModelCatalogLoader().load();
  final url = catalog.localToolBaseUrlFor(
      provider,
      vendor == LocalCodingVendor.codex
          ? AiEndpointType.openaiCompatible
          : AiEndpointType.anthropicMessages);
  if (provider.customHeaders.isNotEmpty) {
    throw LocalCodingServiceSelectionException('${vendor.displayName} 暂不支持该服务的自定义请求头');
  }
  final models = provider.models
      .where(
          (m) => m.enabled && classifyModelId(m.modelId) == ModelModality.text)
      .toList();
  if (models.isEmpty) {
    throw const LocalCodingServiceSelectionException(
        '该服务没有已启用的文本模型，请先在模型服务中配置');
  }
  final apiKey = await store.getApiKey(providerId);
  if (apiKey == null || apiKey.trim().isEmpty) {
    throw const LocalCodingServiceSelectionException(
        '该服务未配置 API Key，请先在模型服务中配置');
  }
  if (!provider.keyVerified) {
    throw LocalCodingServiceSelectionException(
        '请在「模型服务」重新检测 ${provider.name} 的 API Key');
  }
  if (url == null || !localCodingServiceAvailable(vendor, catalog, provider)) {
    throw LocalCodingServiceSelectionException(
        '请检查 ${provider.name} 的 API 地址及其是否支持 ${vendor.displayName} 所需的接口');
  }
  final session = await sessionFactory.open();
  try {
    final previous = await session.byokSettings(target: vendor.cliTarget);
    final model = models
            .where((m) =>
                previous['base_url'] == url && previous['model'] == m.modelId)
            .firstOrNull ??
        models.first;
    await session.byokSettings(
        target: vendor.cliTarget,
        save: true,
        baseUrl: url,
        model: model.modelId,
        desktopModels: localCodingDesktopModels(vendor, provider, model.modelId),
        apiKey: apiKey);
    return provider.name;
  } finally {
    await session.close();
  }
}
