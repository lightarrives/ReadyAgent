import 'dart:async';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_model_provider.dart';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/local_coding_tools/models/local_coding_models.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_bridge_client.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/pending_cli_switch.dart';
import 'package:readyagent_client/pages/model_service/models/ai_endpoint_type.dart';
import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/model_service/services/model_modality_classifier.dart';
import 'package:readyagent_client/pages/model_service/services/model_service_store.dart';
import 'package:readyagent_client/pages/model_service/services/provider_model_fetcher.dart';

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

/// Codex uses these enabled text models for endpoints without model discovery.
/// Claude Desktop accepts Claude model IDs including relay prefixes.
List<String>? localCodingDesktopModels(
    LocalCodingVendor vendor, AiProviderConfig provider, String selected) {
  final claude = vendor == LocalCodingVendor.claude;
  if (!claude && vendor != LocalCodingVendor.codex) return null;
  final ids = {
    for (final model in provider.models)
      if (model.enabled &&
          model.modelId.isNotEmpty &&
          (!claude || isClaudeModelId(model.modelId)) &&
          classifyModelId(model.modelId) == ModelModality.text)
        model.modelId,
  };
  if (ids.isEmpty) return null;
  return [if (ids.remove(selected)) selected, ...ids];
}

/// Repair only an unambiguous, verified BeeBridge profile that is still
/// managed. The caller holds the engine lock. Never infer a switch from a URL.
Future<bool> syncBeeBridgeKey({
  required LocalCodingVendor vendor,
  required String revision,
  required Future<void> Function(LocalCodingTarget) apply,
  required ModelServiceStore store,
  required LocalCodingBridgeSessionFactory sessionFactory,
}) async {
  if (revision.isEmpty) return false;
  final session = await sessionFactory.open();
  late final String id;
  var managedCli = false;
  try {
    final target = vendor.cliTarget;
    final info = await session.byokSettings(target: target);
    final catalog = await const ModelCatalogLoader().load();
    final provider = matchLocalCodingModelProvider(
        vendor, revision, info, catalog, await store.loadProviders());
    if (provider == null || provider.catalogId != 'beebridge' ||
        !localCodingServiceAvailable(vendor, catalog, provider) ||
        (vendor == LocalCodingVendor.claude && catalog.needsClaudeProbe(provider))) {
      return false;
    }
    if (vendor == LocalCodingVendor.claude) {
      final cli = await session.configurationStatus(target);
      managedCli = cli.globalSwitched && cli.switchedToReadyAgent &&
          !cli.globalDrifted && !cli.pathUnsafe && !cli.policyConflict;
    }
    id = provider.id;
    final key = await store.getApiKey(id);
    if (key == null || key.trim().isEmpty) return false;
    final check = await session.byokSettings(target: target, apiKey: key);
    if (check['profile_version'] != revision || check['key_matches'] != false) {
      return false;
    }
  } finally {
    await session.close();
  }
  await prepareLocalCodingService(vendor: vendor, providerId: id, store: store,
      sessionFactory: sessionFactory, repairRevision: revision);
  // A saved key creates a new profile revision. Quiet reconciliation can
  // repair drift within a revision but intentionally rejects a new one.
  await apply(vendor.desktopTarget);
  if (managedCli) await apply(vendor.cliTarget);
  return true;
}

/// Prepare credentials from the selected service without a second picker.
/// Retain its previously selected model, otherwise use its first enabled text model.
Future<String> prepareLocalCodingService({
  required LocalCodingVendor vendor,
  required String providerId,
  required ModelServiceStore store,
  required LocalCodingBridgeSessionFactory sessionFactory,
  ({String url, String modelId, String id})? selection,
  ({String version, String revision})? cliSwitch,
  String? repairRevision,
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
    throw LocalCodingServiceSelectionException(
        '${vendor.displayName} 暂不支持该服务的自定义请求头');
  }
  final models = provider.models
      .where((m) =>
          m.enabled &&
          m.modelId.isNotEmpty &&
          classifyModelId(m.modelId) == ModelModality.text)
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
  final claude = vendor == LocalCodingVendor.claude;
  final probe = claude && catalog.needsClaudeProbe(provider);
  final claudeModels = models.where((m) => isClaudeModelId(m.modelId)).toList();
  final session = await sessionFactory.open();
  try {
    final previous = await session.byokSettings(target: vendor.cliTarget);
    if (repairRevision != null && (previous['profile_version'] != repairRevision ||
        previous['base_url'] != url || provider.catalogId != 'beebridge' || probe)) {
      throw const LocalCodingServiceSelectionException('服务配置已变化，请重新检测');
    }
    // Prefer a Claude model even if an unrelated model was configured first.
    final candidates =
        claude && claudeModels.isNotEmpty ? claudeModels : models;
    var model = selection == null
        ? candidates
                .where((m) =>
                    previous['base_url'] == url &&
                    previous['model'] == m.modelId)
                .firstOrNull ??
            candidates.first
        : models
            .where((m) =>
                selection.url == url &&
                selection.id == m.id &&
                selection.modelId == m.modelId &&
                (!probe || isClaudeModelId(m.modelId)))
            .firstOrNull;
    if (model == null) {
      throw const LocalCodingServiceSelectionException('模型服务配置已变化，请重新选择模型');
    }
    // A saved provider can still list retired models. On an automatic choice
    // prefer the same family, restricted to models the user already enabled.
    var desktopModels = localCodingDesktopModels(vendor, provider, model.modelId);
    final discover = selection == null && (claude
        ? claudeModels.isNotEmpty : provider.catalogId == 'beebridge');
    if (discover) {
      final result = await const ProviderModelFetcher().fetch(
        endpointType: AiEndpointType.anthropicMessages,
        baseUrl: url,
        apiKey: apiKey,
        customHeaders: {'Authorization': 'Bearer $apiKey'},
      ).timeout(const Duration(seconds: 4),
          onTimeout: () => const ProviderModelFetchResult.fail('timeout'));
      if (result.ok) {
        final visible = result.models.map((m) => m.modelId).toSet();
        final available = candidates.where((m) => visible.contains(m.modelId));
        if (available.isEmpty) {
          throw LocalCodingServiceSelectionException(
              '${provider.name} 当前密钥无法使用已启用的 ${claude ? 'Claude ' : ''}模型，请在「模型服务」刷新模型列表后重新选择');
        }
        if (!visible.contains(model.modelId)) {
          final family = RegExp(r'claude-(haiku|sonnet|opus|fable)', caseSensitive: false)
              .firstMatch(model.modelId)?.group(0)?.toLowerCase();
          model = available.where((m) => family != null &&
              m.modelId.toLowerCase().contains(family)).firstOrNull ?? available.first;
        }
        desktopModels = {model.modelId, ...available.map((m) => m.modelId)}.toList();
      }
    }
    final selected = model;
    if (probe) {
      await _checkMessages(provider.name, url, model.modelId, apiKey);
    }
    if (probe || discover) {
      final current = (await store.loadProviders())
          .where((p) => p.id == providerId)
          .firstOrNull;
      if (current == null ||
          !localCodingServiceAvailable(vendor, catalog, current) ||
          current.baseUrl != provider.baseUrl ||
          current.catalogId != provider.catalogId ||
          !current.models.any((m) => m.enabled && m.modelId == selected.modelId) ||
          await store.getApiKey(providerId) != apiKey) {
        throw const LocalCodingServiceSelectionException('检测期间模型服务配置已变化，请重新选择');
      }
    }
    if (repairRevision != null) {
      final status = await session.configurationStatus(vendor.desktopTarget);
      final latest = await session.byokSettings(target: vendor.cliTarget);
      if (!status.globalSwitched || !status.switchedToReadyAgent ||
          status.globalDrifted || status.pathUnsafe || status.policyConflict ||
          latest['profile_version'] != repairRevision) {
        throw const LocalCodingServiceSelectionException('服务配置已变化，请重新检测');
      }
    }
    final saved = await session.byokSettings(
        target: vendor.cliTarget,
        save: true,
        baseUrl: url,
        model: model.modelId,
        desktopModels: desktopModels,
        apiKey: apiKey);
    if (cliSwitch != null && saved['profile_version'] is String) {
      await PendingCliSwitch(saved['profile_version'] as String,
              cliSwitch.version, cliSwitch.revision)
          .save(vendor);
    }
    return provider.name;
  } finally {
    await session.close();
  }
}

// A successful /models read alone does not prove Messages compatibility.
// Only run on an explicit switch, before writing credentials or tool settings.
Future<void> _checkMessages(
    String name, String base, String model, String key) async {
  const timeout = Duration(seconds: 15);
  final dio = Dio(BaseOptions(
    connectTimeout: timeout,
    sendTimeout: timeout,
    receiveTimeout: timeout,
    followRedirects: false,
    validateStatus: (_) => true,
  ));
  Never fail(String reason) =>
      throw LocalCodingServiceSelectionException('$name · $reason，未切换服务');
  try {
    final response = await dio.post<String>(
      '$base/v1/messages',
      options: Options(responseType: ResponseType.plain, headers: {
        'Authorization': 'Bearer $key',
        'anthropic-version': '2023-06-01',
      }),
      data: {
        'model': model,
        'max_tokens': 1,
        'messages': [
          {'role': 'user', 'content': 'Hi'}
        ],
      },
    ).timeout(timeout);
    final code = response.statusCode;
    switch (code) {
      case 200:
        final body = jsonDecode(response.data ?? '');
        if (body is Map &&
            body['type'] == 'message' &&
            body['content'] is List) {
          return;
        }
        fail('返回格式不符合 Anthropic Messages 协议');
      case 401:
      case 403:
        fail('API Key 无效或无权使用 $model（HTTP $code）');
      case 402:
        fail('请检查账户余额或额度（HTTP 402）');
      case 404:
      case 405:
        fail('找不到 /v1/messages 接口或模型 $model（HTTP $code）');
      case 429:
        fail('请求受限，请检查额度或稍后重试');
      default:
        fail('Claude 接口检测失败（HTTP $code），请检查服务地址和模型 $model');
    }
  } on FormatException {
    fail('未返回有效的 Anthropic Messages 数据，请检查 API 地址');
  } on TimeoutException {
    fail('Claude 接口检测超时，请稍后重试');
  } on DioException catch (e) {
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout) {
      fail('Claude 接口检测超时，请稍后重试');
    }
    fail('无法连接 Claude 接口，请检查网络和 API 地址');
  } finally {
    dio.close(force: true);
  }
}
