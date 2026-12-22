import 'package:readyagent_client/pages/model_service/models/balance_reading.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:readyagent_client/routes/route_paths.dart';
import 'package:readyagent_client/pages/model_service/services/local_api_key_file_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:readyagent_client/pages/model_service/models/ai_model_config.dart';
import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/model_service/models/ai_endpoint_type.dart';
import 'package:readyagent_client/pages/model_service/models/catalog_entry.dart';
import 'package:readyagent_client/pages/model_service/services/beebridge_authorization.dart';
import 'package:readyagent_client/pages/model_service/services/beebridge_oauth.dart';
import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/model_service/services/model_service_store.dart';
import 'package:readyagent_client/pages/model_service/providers/model_service_providers.dart';
import 'package:readyagent_client/pages/model_service/widgets/beebridge_account_card.dart';
import 'package:flutter/services.dart';

const result = BeeBridgeAuthorizationResult(
    accountId: 'account-fixture',
    accountName: '测试账号',
    keyId: 42,
    apiBase: 'https://api.beeaicloud.com/v1',
    apiKey: 'inference-fixture',
    models: [
      AiModelConfig(
          id: 'remote', modelId: 'test-model', displayName: 'Test model'),
    ]);

final session = BeeBridgeSession('account-fixture', '测试账号', 'nap_fixture',
    {'api_key:reveal'}, DateTime(2099));

class Attempt implements BeeBridgeAuthorizationAttempt {
  Attempt([this.path = '/authorize']);
  final String path;
  final completer = Completer<BeeBridgeSession>();
  bool cancelled = false;
  @override
  Uri get redirect => Uri.parse('http://127.0.0.1:54120/beebridge/callback');
  @override
  Uri get authorizationUri => Uri.https('bee.example', path);
  @override
  Future<BeeBridgeSession> get result => completer.future;
  @override
  void cancel() {
    cancelled = true;
  }
}

class Auth implements BeeBridgeAuthorization {
  Attempt attempt;
  Auth(this.attempt, {this.upgradeAttempt});
  final Attempt? upgradeAttempt;
  int begins = 0;
  final configuredIds = <int>[];
  BeeBridgeSession? savedSession;
  @override
  Future<BeeBridgeSession?> restore() async => savedSession;
  @override
  Future<BalanceReading?> accountBalance(String accountId) async => null;
  List<BeeBridgeKey> keys = [const BeeBridgeKey(42, '测试 Key', 'default', '不限额度')];
  @override
  Future<List<BeeBridgeKey>> listKeys(BeeBridgeSession s) async => keys;
  @override
  Future<BeeBridgeAuthorizationResult> configure(
          BeeBridgeSession s, int id) async {
    configuredIds.add(id);
    return result;
  }
  @override
  Future<BeeBridgeAuthorizationAttempt> begin(
      {BeeBridgeSession? upgrade}) async {
    begins++;
    return upgrade == null ? attempt : upgradeAttempt!;
  }
}

class Store extends ModelServiceStore {
  Store(LocalApiKeyFileStore files) : super(fileStore: files);
  List<AiProviderConfig> providers = [
    const AiProviderConfig(
        id: 'bee',
        name: '蜂桥',
        catalogId: 'beebridge',
        baseUrl: 'https://old.example',
        customHeaders: {
          'X-Old': 'old'
        },
        models: [
          AiModelConfig(id: 'old', modelId: 'old-model', displayName: 'Old')
        ])
  ];
  bool failSave = false;
  @override
  Future<List<AiProviderConfig>> loadProviders() async => providers;
  @override
  Future<void> saveProviders(List<AiProviderConfig> next) async {
    if (failSave) throw StateError('fixture failure');
    providers = next;
  }
}

Future<void> pumpDialog(WidgetTester tester, BeeBridgeAuthorization auth,
    Future<void> Function(BeeBridgeAuthorizationResult) save,
    {bool preview = false, String configuredAccountId = '', int? configuredKeyId}) async {
  await tester.pumpWidget(MaterialApp(
      home: Builder(
          builder: (context) => Scaffold(
              body: TextButton(
                  onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => BeeBridgeAuthorizationDialog(
                          authorization: auth,
                          preview: preview,
                          configuredAccountId: configuredAccountId,
                          configuredKeyId: configuredKeyId,
                          onAuthorized: save)),
                  child: const Text('open'))))));
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final launches = <String>[];
  var canOpenBrowser = true;
  setUp(() {
    launches.clear();
    canOpenBrowser = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      expect(call.arguments['useWebView'], false);
      launches.add(call.arguments['url'] as String);
      return canOpenBrowser;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    SharedPreferences.setMockInitialValues({});
    ModelServiceStore.clearApiKeyMemoryCache();
  });
  test('desktop uses the public client registered with BeeBridge', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final auth = container.read(beeBridgeAuthorizationProvider)
        as PkceBeeBridgeAuthorization;
    expect(auth.config.clientId, 'zhiban-desktop');
  });

  testWidgets('unavailable auth exposes manual setup and never claims success',
      (tester) async {
    var saves = 0;
    await pumpDialog(tester, const UnavailableBeeBridgeAuthorization(),
        (_) async {
      saves++;
    });
    expect(find.text('蜂桥登录配置不可用'), findsOneWidget);
    expect(find.text('使用 API Key 配置'), findsOneWidget);
    expect(saves, 0);
  });
  testWidgets('preview rehearses consent and sync without auth or persistence',
      (tester) async {
    final auth = Auth(Attempt());
    var saves = 0;
    await pumpDialog(tester, auth, (_) async {
      saves++;
    }, preview: true);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('模拟同意授权'), findsOneWidget);
    expect(find.textContaining('交互演示'), findsOneWidget);
    await tester.tap(find.text('模拟同意授权'));
    await tester.pump();
    expect(find.text('正在确认授权'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text('正在同步配置'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text('授权演示完成'), findsOneWidget);
    expect(find.text('蜂桥账号已连接'), findsNothing);
    expect(auth.begins, 0);
    expect(saves, 0);
    expect(launches, isEmpty);
  });
  testWidgets('preview cancellation discards pending animation',
      (tester) async {
    final auth = Auth(Attempt());
    var saves = 0;
    await pumpDialog(tester, auth, (_) async {
      saves++;
    }, preview: true);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('模拟同意授权'));
    await tester.pump();
    expect(find.text('取消授权'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('授权演示完成'), findsNothing);
    expect(auth.begins, 0);
    expect(saves, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets('login entry starts the browser authorization', (tester) async {
    var saves = 0;
    final auth = Auth(Attempt());
    await tester.pumpWidget(ProviderScope(
        overrides: [
          beeBridgeAuthorizationProvider.overrideWithValue(auth),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: BeeBridgeAccountCard(
          onAuthorized: (_) async {
            saves++;
          },
          onManualConfiguration: () {},
        )))));
    await tester.tap(find.text('使用蜂桥账号登录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('等待浏览器授权'), findsOneWidget);
    expect(launches, [auth.attempt.authorizationUri.toString()]);
    expect(find.text('模拟同意授权'), findsNothing);
    expect(auth.begins, 1);
    expect(saves, 0);
    expect(find.text('取消授权'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    auth.attempt.completer.complete(session);
    await tester.pump();
  });
  testWidgets('declining on the provider page quietly closes the authorization dialog', (tester) async {
    final attempt = Attempt();
    var saves = 0;
    await pumpDialog(tester, Auth(attempt), (_) async => saves++);
    attempt.completer.completeError(const BeeBridgeConsentDeclined());
    await tester.pumpAndSettle();
    expect(find.byType(BeeBridgeAuthorizationDialog), findsNothing);
    expect(find.text('蜂桥授权未完成'), findsNothing);
    expect(attempt.cancelled, isTrue);
    expect(saves, 0);
  });
  testWidgets('cancel discards a late authorization result', (tester) async {
    final attempt = Attempt();
    var saves = 0;
    await pumpDialog(tester, Auth(attempt), (_) async {
      saves++;
    });
    expect(find.text('取消授权'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(attempt.cancelled, isTrue);
    attempt.completer.complete(session);
    await tester.pump();
    expect(saves, 0);
  });
  testWidgets(
      'a single Key opens required authorization automatically and can be cancelled',
      (tester) async {
    final first = Attempt();
    final upgrade = Attempt('/oauth/consent');
    final auth = Auth(first, upgradeAttempt: upgrade);
    var saves = 0;
    await pumpDialog(tester, auth, (_) async {
      saves++;
    });
    first.completer.complete(BeeBridgeSession(session.accountId, session.name,
        session.pat, {'api_key:read'}, session.expiresAt));
    await tester.pumpAndSettle();
    expect(find.text('使用所选 Key'), findsNothing);
    expect(launches, [first.authorizationUri.toString(), upgrade.authorizationUri.toString()]);
    expect(find.text('取消授权'), findsNothing);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(upgrade.cancelled, isTrue);
    upgrade.completer.complete(session);
    await tester.pump();
    expect(saves, 0);
  });
  testWidgets('a single Key is saved once without a selection step',
      (tester) async {
    final attempt = Attempt();
    final saved = Completer<void>();
    var saves = 0;
    await pumpDialog(tester, Auth(attempt), (_) {
      saves++;
      return saved.future;
    });
    attempt.completer.complete(session);
    await tester.pump();
    await tester.pump();
    expect(find.text('使用所选 Key'), findsNothing);
    expect(find.text('正在同步配置'), findsOneWidget);
    expect(find.text('蜂桥账号已连接'), findsNothing);
    saved.complete();
    await tester.pumpAndSettle();
    expect(find.text('蜂桥账号已连接'), findsOneWidget);
    expect(saves, 1);
  });
  for (final openTools in [true, false]) {
    testWidgets('saved connection can ${openTools ? 'open tools' : 'dismiss'}',
        (tester) async {
      final auth = Auth(Attempt())..savedSession = session;
      final router = GoRouter(
        initialLocation: RoutePaths.modelService,
        routes: [
          GoRoute(
            path: RoutePaths.modelService,
            builder: (_, __) => Scaffold(body: BeeBridgeAccountCard(
              onAuthorized: (_) async {},
              onManualConfiguration: () => fail('Unexpected manual setup'),
            )),
          ),
          GoRoute(path: RoutePaths.localCodingTools,
              builder: (_, __) => const Scaffold(body: Text('本地开发工具'))),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(ProviderScope(overrides: [
        beeBridgeAuthorizationProvider.overrideWithValue(auth),
      ], child: MaterialApp.router(routerConfig: router)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('使用蜂桥账号登录'));
      await tester.pumpAndSettle();
      expect(find.text(session.name), findsOneWidget);
      expect(find.text('完成'), findsNothing);
      await tester.tap(openTools ? find.text('前往本地开发工具') : find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.byType(BeeBridgeAuthorizationDialog), findsNothing);
      expect(router.routeInformationProvider.value.uri.path,
          openTools ? RoutePaths.localCodingTools : RoutePaths.modelService);
    });
  }

  testWidgets('a first connection preselects the first available Key after refresh',
      (tester) async {
    final auth = Auth(Attempt())..savedSession = session;
    auth.keys.clear();
    var saves = 0;
    await pumpDialog(tester, auth, (_) async => saves++);
    expect(find.text('请选择模型 Key'), findsOneWidget);
    auth.keys.addAll(const [
      BeeBridgeKey(51, '首选', '', ''),
      BeeBridgeKey(42, '备用', '', ''),
    ]);
    await tester.tap(find.text('刷新 Key 列表'));
    await tester.pumpAndSettle();
    expect(find.text('首选 (#51)'), findsOneWidget);
    expect(find.text('备用 (#42)'), findsNothing);
    expect(tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '使用所选 Key')).onPressed, isNotNull);
    expect(saves, 0);
  });

  testWidgets('changing the saved Key saves immediately and a failed save can be retried', (tester) async {
    final auth = Auth(Attempt())..savedSession = session;
    auth.keys.insert(0, const BeeBridgeKey(43, '备用', '', ''));
    var saves = 0;
    await pumpDialog(tester, auth, (_) async {
      if (++saves == 1) throw StateError('fixture');
    }, configuredAccountId: session.accountId, configuredKeyId: 42);
    expect(find.text('当前使用的 Key'), findsNothing);
    expect(find.text('保存更改'), findsNothing);
    Future<void> pick(String option) async {
      await tester.tap(find.text('测试 Key (#42)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    await pick('测试 Key (#42)');
    expect(auth.configuredIds, isEmpty);
    await pick('备用 (#43)');
    expect(find.text('模型配置未保存'), findsOneWidget);
    await tester.tap(find.text('返回 Key 列表'));
    await tester.pumpAndSettle();
    expect(find.text('测试 Key (#42)'), findsOneWidget);
    await pick('备用 (#43)');
    expect(auth.configuredIds, [43, 43]);
    expect(saves, 2);
    expect(find.text('蜂桥账号已连接'), findsOneWidget);
  });

  testWidgets('switching accounts waits for a Key selection', (tester) async {
    final auth = Auth(Attempt())..savedSession = session;
    await pumpDialog(tester, auth, (_) async {}, configuredAccountId: session.accountId, configuredKeyId: 42);
    await tester.tap(find.text('切换账号'));
    await tester.pump();
    expect(launches, [auth.attempt.authorizationUri.toString()]);
    auth.attempt.completer.complete(BeeBridgeSession('other', session.name, 'fixture',
        session.scopes, session.expiresAt));
    await tester.pumpAndSettle();
    expect(find.text('请选择模型 Key'), findsOneWidget);
    expect(auth.configuredIds, isEmpty);
  });

  testWidgets('unavailable saved Key leaves available alternatives unselected', (tester) async {
    final auth = Auth(Attempt())..savedSession = session;
    await pumpDialog(tester, auth, (_) async {}, configuredAccountId: session.accountId, configuredKeyId: 99);
    expect(find.text('原 Key 已不可用，请重新选择。'), findsOneWidget);
    expect(find.text('请选择模型 Key'), findsOneWidget);
    expect(find.text('保存更改'), findsNothing);
  });

  testWidgets('failed external launch retries the same authorization URL',
      (tester) async {
    canOpenBrowser = false;
    final attempt = Attempt();
    final auth = Auth(attempt);
    await pumpDialog(tester, auth, (_) async {});
    expect(find.text('未能打开默认浏览器'), findsOneWidget);
    canOpenBrowser = true;
    await tester.tap(find.text('重新打开浏览器'));
    await tester.pumpAndSettle();
    expect(find.text('等待浏览器授权'), findsOneWidget);
    expect(launches, List.filled(2, attempt.authorizationUri.toString()));
    expect(auth.begins, 1);
    attempt.completer.completeError(StateError('secret-fixture'));
    await tester.pumpAndSettle();
    expect(find.text('蜂桥授权未完成'), findsOneWidget);
    expect(find.textContaining('secret-fixture'), findsNothing);
  });
  testWidgets('waiting authorization expires and releases the attempt',
      (tester) async {
    final attempt = Attempt();
    final auth = Auth(attempt);
    await pumpDialog(tester, auth, (_) async {});
    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(find.text('蜂桥授权已超时'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsOneWidget);
    expect(find.text('关闭'), findsNothing);
    expect(find.text('重新登录蜂桥'), findsNothing);
    expect(attempt.cancelled, isTrue);
    auth.attempt = Attempt();
    await tester.tap(find.text('检查已有连接'));
    await tester.pumpAndSettle();
    expect(auth.begins, 1);
    expect(find.text('本机没有可恢复的蜂桥连接'), findsOneWidget);
    await tester.tap(find.text('发起授权'));
    await tester.pumpAndSettle();
    expect(auth.begins, 2);
    expect(find.text('等待浏览器授权'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    auth.attempt.completer.complete(session);
    await tester.pump();
  });

  testWidgets('recovering a saved connection skips duplicate first authorization',
      (tester) async {
    final auth = Auth(Attempt());
    await pumpDialog(tester, auth, (_) async {});
    auth.attempt.completer.completeError(const BeeBridgeAuthorizationTimedOut());
    await tester.pumpAndSettle();
    auth.savedSession = session;
    await tester.tap(find.text('检查已有连接'));
    await tester.pumpAndSettle();
    expect(find.text('蜂桥账号已连接'), findsOneWidget);
    expect(auth.begins, 1);
  });

  testWidgets('failed save returns to the selected Key without another login',
      (tester) async {
    final auth = Auth(Attempt());
    var saves = 0;
    await pumpDialog(tester, auth, (_) async {
      if (++saves == 1) throw StateError('fixture');
    });
    auth.attempt.completer.complete(session);
    await tester.pumpAndSettle();
    expect(find.text('模型配置未保存'), findsOneWidget);
    await tester.tap(find.text('返回 Key 列表'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('使用所选 Key'));
    await tester.pumpAndSettle();
    expect(find.text('蜂桥账号已连接'), findsOneWidget);
    expect(auth.begins, 1);
    expect(saves, 2);
  });
  for (final fail in [false, true]) {
    test(
        'account import ${fail ? 'rolls back on failed save' : 'uses existing provider and isolated key store'}',
        () async {
      final root = await Directory.systemTemp.createTemp('bee-key-test-');
      addTearDown(() => root.delete(recursive: true));
      final store = Store(LocalApiKeyFileStore(root: root))..failSave = fail;
      await store.setApiKey('bee', 'old-key-fixture');
      final container = ProviderContainer(overrides: [
        modelServiceStoreProvider.overrideWithValue(store),
        modelCatalogProvider
            .overrideWith((ref) async => const ModelCatalog(providers: [
                  CatalogProviderEntry(
                      id: 'beebridge',
                      name: '蜂桥 BeeBridge',
                      endpointType: AiEndpointType.openaiCompatible,
                      baseUrl: 'https://api.bee.example/v1')
                ], modelsByProviderId: {})),
      ]);
      addTearDown(container.dispose);
      await container.read(modelProvidersProvider.future);
      final save = container
          .read(modelProvidersProvider.notifier)
          .connectBeeBridgeAccount(result);
      if (fail) {
        await expectLater(save, throwsStateError);
        expect(await store.getApiKey('bee'), 'old-key-fixture');
        expect(
            container
                .read(modelProvidersProvider)
                .value!
                .single
                .authorizedAccountId,
            isEmpty);
        return;
      }
      expect(await save, 'bee');
      expect(store.providers, hasLength(1));
      final provider = store.providers.single;
      expect(provider.enabled, isTrue);
      expect(provider.baseUrl, 'https://api.beeaicloud.com/v1');
      expect(provider.customHeaders, isEmpty);
      expect(provider.models.single.modelId, 'test-model');
      expect(provider.authorizedAccountId, 'account-fixture');
      expect(AiProviderConfig.fromJson(provider.toJson()).authorizedAccountName,
          '测试账号');
      ModelServiceStore.clearApiKeyMemoryCache();
      expect(await store.getApiKey('bee'), 'inference-fixture');
      expect(
          jsonEncode(provider.toJson()), isNot(contains('inference-fixture')));
    });
  }
}
