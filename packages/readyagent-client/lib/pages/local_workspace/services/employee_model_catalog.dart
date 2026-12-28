import '../../local_coding_tools/models/local_coding_models.dart';
import '../../local_coding_tools/services/local_coding_bridge_client.dart';
import '../../local_coding_tools/services/local_coding_model_provider.dart';
import '../../model_service/models/ai_provider_config.dart';
import '../../model_service/models/ai_endpoint_type.dart';
import '../../model_service/services/provider_model_fetcher.dart';
import '../../model_service/services/model_catalog_loader.dart';
import '../../model_service/services/model_modality_classifier.dart';
import '../../model_service/services/model_service_store.dart';
import 'community_runtime.dart';
import 'local_model_client.dart';

typedef EmployeeModelChoice = ({String source, String id, String label});

class EmployeeModelCatalog {
  const EmployeeModelCatalog(
    this.source,
    this.models, {
    this.claudeService,
    this.providerId,
  });
  final ({String providerId, String baseUrl})? claudeService;
  final String source;
  final String? providerId;
  String? get defaultModel => models.keys.firstOrNull;
  String? resolve(EmployeeModelChoice? choice) =>
      choice != null && contains(choice) ? choice.id : defaultModel;
  final Map<String, String> models;

  bool contains(EmployeeModelChoice choice) =>
      choice.source == source && models.containsKey(choice.id);

  static Future<EmployeeModelCatalog> load(String engine) async {
    final managed = await managedCatalog(engine, refresh: true);
    if (managed != null) return managed;
    final menu = await CommunityRuntime.officialModels(engine);
    return EmployeeModelCatalog('$engine:cli', menu.models);
  }

  static Future<String?> checkEngine(String engine) async {
    final managed = await managedCatalog(engine);
    final login = await CommunityRuntime.checkEngine(
      engine,
      official: managed == null,
    );
    if (managed != null) {
      if (managed.defaultModel == null) {
        throw const LocalModelException('请在「模型服务」启用适用于该引擎的文本模型。');
      }
      await managed.claudeRoute();
    }
    return login;
  }

  Future<({String baseUrl, String apiKey})?> claudeRoute() async {
    final service = claudeService;
    if (service == null) return null;
    final key = await const ModelServiceStore().getApiKey(service.providerId);
    if (key == null || key.trim().isEmpty) {
      throw const LocalModelException('所选模型服务缺少 API Key，请检查模型服务配置');
    }
    return (baseUrl: service.baseUrl, apiKey: key);
  }

  static Future<EmployeeModelCatalog?> managedCatalog(String engine,
      {bool refresh = false}) async {
    final vendor = LocalCodingVendor.values.byName(engine);
    try {
      return await _readManaged(vendor, refresh);
    } on LocalCodingBridgeException catch (error) {
      throw LocalModelException(error.userMessage);
    }
  }

  static Future<EmployeeModelCatalog?> _readManaged(
    LocalCodingVendor vendor,
    bool refresh,
  ) async {
    final session = await ProcessLocalCodingBridgeSessionFactory().open();
    late final Map<String, dynamic> info;
    try {
      // Claude Desktop has an independent configuration. Its service picker
      // applies there, while BYOK profiles are stored under the vendor's CLI target.
      var status = await session.configurationStatus(vendor.desktopTarget);
      if ((status.currentService == LocalCodingCurrentService.official ||
              status.currentService == LocalCodingCurrentService.external) &&
          !status.pathUnsafe &&
          !status.globalDrifted &&
          !status.policyConflict) {
        status = await session.configurationStatus(vendor.cliTarget);
      }
      if (status.pathUnsafe ||
          status.globalDrifted ||
          status.policyConflict ||
          status.currentService == LocalCodingCurrentService.unknown) {
        throw const LocalModelException('无法确认当前服务，请在本地开发工具中检查引擎配置');
      }
      if (!status.switchedToReadyAgent) return null;
      if (!status.globalSwitched) {
        throw const LocalModelException('请先在本地开发工具中应用模型服务');
      }
      info = await session.byokSettings(target: vendor.cliTarget);
      if (info['key_configured'] != true) {
        throw const LocalModelException('所选模型服务缺少 API Key，请在本地开发工具中重新应用服务。');
      }
      final revision = info['profile_version'] as String? ?? '';
      final provider = matchLocalCodingModelProvider(
        vendor,
        revision,
        info,
        await const ModelCatalogLoader().load(),
        await const ModelServiceStore().loadProviders(),
      );
      if (provider == null) {
        throw const LocalModelException('无法匹配当前模型服务，请在本地开发工具中重新选择服务');
      }
      final base = info['base_url'] as String;
      Set<String>? available;
      if (provider.catalogId == 'beebridge') {
        final key = await const ModelServiceStore().getApiKey(provider.id);
        if (key == null || key.trim().isEmpty || !provider.keyVerified) {
          throw const LocalModelException('请在模型服务中检查蜂桥密钥');
        }
        final target = vendor.cliTarget;
        final check = await session.byokSettings(target: target, apiKey: key);
        if (check['profile_version'] != revision ||
            check['key_matches'] != true) {
          throw const LocalModelException('蜂桥密钥已更改，请打开本地开发工具自动同步');
        }
        // Only a complete response may replace this profile's last good list.
        // Opening the menu refreshes it; ordinary sends reuse the same result.
        final saved = _visible[vendor];
        final cached = saved?.revision == revision ? saved : null;
        // A complete desktop refresh survives restore and app restart. Never
        // fall straight back to an old Claude-only selection on a slow GET.
        final verified = cached?.ids ??
            (check['discovered_models'] as List?)?.whereType<String>().toSet();
        available = verified ??
            (info['desktop_models'] as List?)?.whereType<String>().toSet();
        if (refresh ||
            cached == null ||
            DateTime.now().difference(cached.at) >=
                const Duration(minutes: 5)) {
          final result = await const ProviderModelFetcher().fetch(
            endpointType: vendor == LocalCodingVendor.codex
                ? AiEndpointType.openaiCompatible
                : AiEndpointType.anthropicMessages,
            baseUrl: base,
            apiKey: key,
            customHeaders: {'Authorization': 'Bearer $key'},
          ).timeout(const Duration(seconds: 4),
              onTimeout: () => const ProviderModelFetchResult.fail('timeout'));
          final active = await session.byokSettings(target: target);
          if (active['profile_version'] != revision || active['base_url'] != base) {
            throw const LocalModelException('模型服务已切换，请重新选择模型');
          }
          if (result.ok) {
            final ids = result.models.map((m) => m.modelId).toSet();
            if (hasCompatibleModels(vendor, ids)) {
              available = ids;
              _visible[vendor] =
                  (revision: revision, ids: ids, at: DateTime.now());
            } else {
              // Empty discovery must neither erase the verified picker nor
              // turn manually configured hints into a verified response.
              available = verified ?? const <String>{};
            }
          } else if (!result.insufficientBalance &&
              (result.statusCode == 401 || result.statusCode == 403)) {
            _visible.remove(vendor);
            throw const LocalModelException('模型服务拒绝读取模型列表，请检查密钥及模型权限。');
          }
        }
      }
      return fromProvider(vendor, provider, revision, base,
          available: available);
    } finally {
      await session.close();
    }
  }

  static final _visible =
      <LocalCodingVendor, ({String revision, Set<String> ids, DateTime at})>{};

  static bool hasCompatibleModels(LocalCodingVendor vendor, Set<String> ids) =>
      ids.any((id) => classifyModelId(id) == ModelModality.text &&
          (vendor != LocalCodingVendor.claude || isClaudeModelId(id)));

  static EmployeeModelCatalog fromProvider(
    LocalCodingVendor vendor,
    AiProviderConfig provider,
    String revision,
    String baseUrl, {
    Set<String>? available,
  }) {
    // BeeBridge's account catalogue spans several model families. Its Claude
    // Desktop picker exposes the Claude family, including dated versions.
    final claude = vendor == LocalCodingVendor.claude;
    final claudeFamilyOnly = claude && provider.catalogId == 'beebridge';
    final models = {
      for (final m in provider.models)
        if (m.enabled &&
            m.modelId.isNotEmpty &&
            classifyModelId(m.modelId) == ModelModality.text &&
            (available == null || available.contains(m.modelId)) &&
            (!claudeFamilyOnly || isClaudeModelId(m.modelId)))
          m.modelId: m.displayName.trim().isEmpty ? m.modelId : m.displayName,
    };
    // Saved BeeBridge profiles can predate newly discovered models. Use the
    // current key's catalogue, keeping Claude aligned with its desktop picker.
    // Keep saved ordering/labels and explicit opt-outs. Never persist these
    // extra choices to another tool or use them as a fallback on key changes.
    if ((vendor == LocalCodingVendor.codex || claude) &&
        provider.catalogId == 'beebridge' &&
        available != null) {
      final saved = provider.models.map((m) => m.modelId).toSet();
      for (final id in available) {
        if (!saved.contains(id) &&
            id.isNotEmpty &&
            id.length <= 256 &&
            !id.startsWith('-') &&
            (!claude || isClaudeModelId(id)) &&
            !RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(id) &&
            classifyModelId(id) == ModelModality.text) {
          models[id] = id;
        }
      }
    }
    return EmployeeModelCatalog(
      '${vendor.name}:${provider.id}:$revision',
      models,
      providerId: provider.id,
      claudeService:
          claude ? (providerId: provider.id, baseUrl: baseUrl) : null,
    );
  }
}
