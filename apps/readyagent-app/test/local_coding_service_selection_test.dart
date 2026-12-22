import 'dart:convert';
import 'dart:io';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_trace.dart';

import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_model_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexwork/pages/local_coding_tools/local_coding_service_selection.dart';
import 'package:readyagent_client/pages/local_coding_tools/models/local_coding_models.dart';
import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/model_service/models/ai_model_config.dart';
import 'package:readyagent_client/pages/model_service/services/model_service_store.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_bridge_client.dart';
import 'local_coding_api_settings_test.dart' show FakeFactory, FakeSession;

class _ProbeSession extends FakeSession implements LocalCodingBridgeSessionFactory {
  int opens = 0;
  int closes = 0;
  bool fail = false;
  final detected = <LocalCodingTarget>[];

  @override
  Future<LocalCodingBridgeSession> open() async {
    opens++;
    return this;
  }

  @override
  Future<LocalCodingToolState> detect(LocalCodingTarget target) async {
    detected.add(target);
    if (fail) throw StateError('missing bridge');
    return LocalCodingToolState.unreadable(target);
  }

  @override
  Future<void> close() async => closes++;
}

class _BeeFactory implements LocalCodingBridgeSessionFactory {
  final session = _BeeSession();
  @override
  Future<LocalCodingBridgeSession> open() async => session;
}

class _BeeSession extends FakeSession {
  String stored = 'stale';
  @override
  Future<LocalCodingConfigurationStatus> configurationStatus(LocalCodingTarget target) async =>
      LocalCodingConfigurationStatus(target: target, state: LocalCodingConfigurationState.notConfigured,
          verificationLevel: 'l2', nextActions: const [], globalSwitched: true,
          currentService: LocalCodingCurrentService.readyagent);

  @override
  Future<Map<String, dynamic>> byokSettings({required LocalCodingTarget target,
    String? baseUrl, String? model, List<String>? desktopModels, String? apiKey,
    bool save = false, bool delete = false}) async {
    if (save) {
      expect(baseUrl, 'https://api.beeaicloud.com');
      stored = apiKey!;
      saved = {'model': model};
    }
    return {'profile_version': 'rev', 'model': 'claude-opus', 'base_url': 'https://api.beeaicloud.com',
      'key_configured': true, if (apiKey != null) 'key_matches': apiKey == stored};
  }
}

class _PickerSession extends _ProbeSession {
  _PickerSession(this.endpoint, this.sameKey);
  final String endpoint;
  final bool sameKey;

  @override
  Future<Map<String, dynamic>> byokSettings({required LocalCodingTarget target,
      String? baseUrl, String? model, List<String>? desktopModels,
      String? apiKey, bool save = false, bool delete = false}) async {
    expect(save, isFalse);
    return {
      'base_url': endpoint,
      'model': 'claude-opus',
      'desktop_models': ['claude-opus'],
      'profile_version': 'profile-1',
      'key_matches': sameKey,
      'discovered_models': ['claude-opus'],
    };
  }
}

class _LoopbackHttp extends HttpOverrides {}

class _NoForegroundHttp extends HttpOverrides {
  int clients = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    throw StateError('unexpected HTTP during selection');
  }
}

class _Store extends ModelServiceStore {
  AiProviderConfig provider = const AiProviderConfig(
    id: 'test',
    name: '测试服务',
    enabled: true,
    keyVerified: true,
    baseUrl: 'https://model.example/v1',
    models: [
      AiModelConfig(id: 'first', modelId: 'gpt-first', displayName: 'First'),
      AiModelConfig(
          id: 'previous', modelId: 'gpt-demo', displayName: 'Previous'),
    ],
  );
  String? key = 'fixture-key';
  @override
  Future<List<AiProviderConfig>> loadProviders() async => [provider];
  @override
  Future<String?> getApiKey(String providerId) async => key;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Claude 推断路由空列表仅沿用同凭证缓存，诊断保留上游凭据以外的请求信息',
      () => HttpOverrides.runWithHttpOverrides(() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final endpoint = 'http://127.0.0.1:${server.port}/private-tenant';
    final store = _Store();
    store.provider = store.provider.copyWith(baseUrl: '$endpoint/v1', models: [
      const AiModelConfig(id: '1', modelId: 'claude-opus', displayName: 'Claude')
    ]);
    server.listen((request) async {
      expect(request.method, 'GET');
      request.response.headers.contentType = ContentType.json;
      request.response.headers.set('X-Request-ID', 'req-123456');
      request.response.write('{"data":[],"note":"private-body"}');
      await request.response.close();
    });
    for (final sameKey in [true, false]) {
      final session = _PickerSession(endpoint, sameKey);
      await LocalCodingTrace.run('switch', 'claude', () async {
        final result = prepareLocalCodingService(vendor: LocalCodingVendor.claude,
            providerId: 'test', store: store, sessionFactory: session);
        if (sameKey) {
          expect(await result, store.provider.name);
        } else {
          await expectLater(result, throwsA(isA<LocalCodingServiceSelectionException>()));
        }
        final raw = utf8.decode(await LocalCodingTrace.current!.exportReport());
        for (final secret in ['private-body', 'private-tenant', 'fixture-key']) {
          expect(raw, isNot(contains(secret)));
        }
        final data = jsonDecode(raw)['client']['modelDiscovery'];
        expect(data['httpStatus'], 200);
        expect(data['requestId'], 'req-123456');
        expect(data['rowsReceived'], 0);
        expect(data['outcome'], 'empty_data');
        expect(data['cache'], sameKey ? 'verified_same_profile' : 'not_used');
      });
    }
  }, _LoopbackHttp()));
  test('预检只检查本工具，不写配置，会话只能取一次', () async {
    final factory = _ProbeSession();
    final warm = LocalCodingSwitchWarmup(LocalCodingVendor.codex, factory);
    final session = await warm.open();
    warm.dispose();
    expect(factory.opens, 1);
    expect(factory.closes, 0);
    expect(factory.detected, [LocalCodingTarget.codexDesktop]);
    expect(factory.saved, isNull);
    await session.close();
    await (await warm.open()).close();
    expect(factory.opens, 2);
    expect(factory.closes, 2);
  });
  test('预检失败关闭旧进程，切换时使用新进程', () async {
    final factory = _ProbeSession()..fail = true;
    final warm = LocalCodingSwitchWarmup(LocalCodingVendor.claude, factory);
    final session = await warm.open();
    expect(factory.opens, 2);
    expect(factory.closes, 1);
    expect(factory.detected, [LocalCodingTarget.claudeDesktop]);
    await session.close();
  });
  testWidgets('未选择服务商时，关闭页面或超过五秒会回收会话', (tester) async {
    for (final cancel in [true, false]) {
      final factory = _ProbeSession();
      final warm = LocalCodingSwitchWarmup(LocalCodingVendor.claude, factory);
      if (cancel) warm.dispose();
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(warm.available, isFalse);
      expect(factory.closes, 1);
      expect(factory.saved, isNull);
    }
  });
  test('蜂桥只同步已验证且匹配当前版本的密钥，重复检测不重写', () async {
    final factory = _BeeFactory();
    final store = _Store()..provider = const AiProviderConfig(
        id: 'bee', catalogId: 'beebridge', name: '蜂桥', enabled: true,
        keyVerified: true, baseUrl: 'https://api.beeaicloud.com/v1',
        models: [AiModelConfig(id: 'm', modelId: 'claude-opus', displayName: 'Opus')]);
    final applied = <LocalCodingTarget>[];
    Future<bool> sync(String revision) => syncBeeBridgeKey(vendor: LocalCodingVendor.claude,
        apply: (target) async => applied.add(target),
        revision: revision, store: store, sessionFactory: factory);
    expect(await sync('different'), isFalse);
    expect(factory.session.saved, isNull);
    expect(await sync('rev'), isTrue);
    expect(factory.session.stored, store.key);
    expect(applied, [LocalCodingTarget.claudeDesktop, LocalCodingTarget.claudeCli]);
    applied.clear();
    factory.session.saved = null;
    expect(await sync('rev'), isFalse);
    expect(applied, isEmpty);
    expect(factory.session.saved, isNull);
  });
  for (final vendor in LocalCodingVendor.profileVendors) {
    test('${vendor.name} 蜂桥切换前台只处理本地设置，不访问模型或推理接口', () async {
      final store = _Store()..provider = const AiProviderConfig(
        id: 'bee', catalogId: 'beebridge', name: '蜂桥', enabled: true,
        keyVerified: true, baseUrl: 'https://api.beeaicloud.com/v1',
        models: [
          AiModelConfig(id: 'g', modelId: 'gpt-test', displayName: 'GPT'),
          AiModelConfig(id: 'c', modelId: 'claude-opus', displayName: 'Opus'),
        ],
      );
      final http = _NoForegroundHttp();
      final factory = FakeFactory();
      await HttpOverrides.runWithHttpOverrides(
        () => prepareLocalCodingService(vendor: vendor, providerId: 'bee',
            store: store, sessionFactory: factory), http);
      expect(http.clients, 0);
      expect(factory.session.saved!['desktop_models'],
          vendor == LocalCodingVendor.codex ? ['gpt-test', 'claude-opus'] : ['claude-opus']);
    });
  }
  for (final existing in [false, true]) {
    test('自动选择模型：保留已有模型=$existing', () async {
      final factory = FakeFactory();
      factory.session.existing = existing;
      final name = await prepareLocalCodingService(
        vendor: LocalCodingVendor.codex,
        providerId: 'test',
        store: _Store(),
        sessionFactory: factory,
      );
      expect(name, '测试服务');
      expect(
          factory.session.saved?['model'], existing ? 'gpt-demo' : 'gpt-first');
    });
  }
  for (final issue in [
    'disabled',
    'no-key',
    'no-model',
    'invalid-url',
    'protocol'
  ]) {
    test('无效服务在写入前拒绝：$issue', () async {
      final store = _Store();
      switch (issue) {
        case 'disabled':
          store.provider = store.provider.copyWith(enabled: false);
        case 'no-key':
          store.key = null;
        case 'no-model':
          store.provider = store.provider.copyWith(models: []);
        case 'invalid-url':
          store.provider =
              store.provider.copyWith(baseUrl: 'http://external.example');
      }
      final factory = FakeFactory();
      await expectLater(
          prepareLocalCodingService(
            vendor: issue == 'protocol'
                ? LocalCodingVendor.claude
                : LocalCodingVendor.codex,
            providerId: 'test',
            store: store,
            sessionFactory: factory,
          ),
          throwsA(isA<LocalCodingServiceSelectionException>()));
      expect(factory.session.saved, isNull);
    });
  }

  for (final status in [
    'retired-model',
    'no-match',
    'list-forbidden',
    'balance',
    'offline',
    'slow',
    'unauthorized',
    'changed-key'
  ]) {
    test(
        'Claude 仅 GET 模型列表，保留路由前缀，不调用 Messages：$status',
        () => HttpOverrides.runWithHttpOverrides(() async {
              final server =
                  await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
              addTearDown(() => server.close(force: true));
              final base = 'http://127.0.0.1:${server.port}/tenant';
              final store = _Store();
              store.provider =
                  store.provider.copyWith(baseUrl: '$base/v1/', models: [
                ...store.provider.models,
                const AiModelConfig(
                    id: 'a', modelId: 'C7-claude-opus5.5', displayName: 'A'),
                const AiModelConfig(
                    id: 'b', modelId: 'C7-claude-fable5.2', displayName: 'B'),
                if (status == 'retired-model')
                  const AiModelConfig(
                      id: 'b2', modelId: 'C7-claude-opus5.6', displayName: 'B2'),
                const AiModelConfig(
                    id: 'c', modelId: 'notclaude-opus', displayName: 'C'),
                const AiModelConfig(
                    id: 'd',
                    modelId: 'custom-claude-off',
                    displayName: 'D',
                    enabled: false),
              ]);
              final catalog = await const ModelCatalogLoader().load();
              const vendor = LocalCodingVendor.claude;
              expect(
                  localCodingServiceAvailable(vendor, catalog, store.provider),
                  isTrue);
              expect(
                  localCodingServiceAvailable(
                      vendor,
                      catalog,
                      store.provider.copyWith(
                          baseUrl: 'https://invalid.example/v1?redirect=test')),
                  isFalse);
              final calls = <String>[];
              final expectedModel = status == 'retired-model'
                  ? 'C7-claude-opus5.6' : 'C7-claude-opus5.5';
              server.listen((request) async {
                calls.add(request.uri.path);
                expect(request.method, 'GET');
                if (status == 'changed-key') store.key = 'new-key';
                if (status == 'slow') {
                  await Future<void>.delayed(const Duration(seconds: 3));
                }
                request.response.headers.contentType = ContentType.json;
                if (status == 'retired-model' || status == 'no-match') {
                  request.response.write(jsonEncode({'data': [
                    {'id': 'custom-claude-off'},
                    if (status == 'retired-model') ...[
                      {'id': 'C7-claude-fable5.2'},
                      {'id': 'C7-claude-opus5.6'},
                    ]
                  ]}));
                } else if (status == 'balance') {
                  request.response.statusCode = 403;
                  request.response.write(jsonEncode({'error': {'message': '余额不足，Insufficient balance'}}));
                } else {
                  request.response.statusCode = status == 'list-forbidden' ? 403 : status == 'unauthorized' ? 401 : 503;
                }
                await request.response.close();
              });
              final factory = FakeFactory();
              var lowBalance = false;
              final result = prepareLocalCodingService(
                  onInsufficientBalance: () => lowBalance = true,
                  vendor: vendor,
                  providerId: 'test',
                  store: store,
                  sessionFactory: factory);
              if (status == 'balance' || status == 'offline' || status == 'slow' || status == 'retired-model') {
                expect(await result.timeout(const Duration(seconds: 2)), store.provider.name);
                expect(lowBalance, status == 'balance');
                final saved = factory.session.saved!;
                expect(saved['url'], base);
                expect(saved['model'], expectedModel);
                expect(saved['desktop_models'],
                    [expectedModel, 'C7-claude-fable5.2']);
                expect(
                    matchLocalCodingModelProvider(
                        vendor,
                        'rev',
                        {
                          'base_url': saved['url'],
                          'model': saved['model'],
                          'profile_version': 'rev',
                        },
                        catalog,
                        [store.provider]),
                    store.provider);
              } else {
                await expectLater(
                    result,
                    throwsA(isA<LocalCodingServiceSelectionException>().having(
                        (e) => e.message,
                        'reason',
                        isNot(contains('fixture-key'))).having(
                        (e) => e.diagnosticCode, 'diagnostic code',
                        switch (status) {
                          'no-match' => 'LCT-CLAUDE_DESKTOP-CONFIG-NO_CLAUDE_MODELS',
                          'list-forbidden' => 'LCT-CLAUDE_DESKTOP-CONFIG-MODEL_ACCESS_DENIED',
                          _ => null,
                        })));
                expect(factory.session.saved, isNull);
              }
              expect(calls, ['/tenant/v1/models']);
            }, _LoopbackHttp()));
  }
}
