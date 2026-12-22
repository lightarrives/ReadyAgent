import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexwork/layout/widgets/sidebar_provider_balances.dart';
import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/model_service/providers/model_service_providers.dart';
import 'package:readyagent_client/pages/model_service/providers/provider_balance_provider.dart';
import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/model_service/services/provider_recharge.dart';

class _Providers extends ModelProvidersNotifier {
  @override
  Future<void> updateProvider(AiProviderConfig updated) async {
    state = AsyncData([
      for (final p in state.requireValue) p.id == updated.id ? updated : p,
    ]);
  }

  @override
  Future<List<AiProviderConfig>> build() async => [
        for (int i = 1; i <= 5; i++)
          AiProviderConfig(
              id: '$i',
              name: ['蜂桥', '深度求索 DeepSeek', '四字名称', '服务商4', '服务商5'][i - 1],
              catalogId: [
                'beebridge',
                'deepseek',
                null,
                'new-api',
                null
              ][i - 1],
              baseUrl: i == 4 ? 'https://instance.example/relay/v1' : '',
              enabled: i < 5),
      ];
}

class _BeeOnly extends ModelProvidersNotifier {
  _BeeOnly(this.account);
  final String account;

  @override
  Future<List<AiProviderConfig>> build() async => [
        AiProviderConfig(
            id: 'bee',
            name: '蜂桥',
            catalogId: 'beebridge',
            enabled: true,
            authorizedAccountId: account),
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ModelCatalog catalog;
  setUpAll(() async => catalog = await const ModelCatalogLoader().load());

  test(
      'billing overrides survive reload and external endpoints require their own destination',
      () {
    final entry = catalog.providers.firstWhere((p) => p.id == 'deepseek');
    const proxy = AiProviderConfig(
        id: 'relay',
        name: 'relay',
        catalogId: 'deepseek',
        baseUrl: 'https://relay.example/v1');
    expect(ProviderRecharge.destination(proxy, entry), isNull);
    final saved = proxy.copyWith(rechargeUrl: 'https://pay.example/credits');
    expect(
        ProviderRecharge.destination(
            AiProviderConfig.fromJson(saved.toJson()), entry),
        Uri.parse('https://pay.example/credits'));
    expect(ProviderRecharge.webUrl('file:///etc/hosts'), isNull);
    expect(ProviderRecharge.webUrl('https://token@pay.example/'), isNull);
  });

  for (final account in ['', 'connected']) {
    testWidgets(
        'hides BeeBridge when no account balance is available ($account)',
        (tester) async {
      var queries = 0;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          modelProvidersProvider.overrideWith(() => _BeeOnly(account)),
          providerBalanceProvider.overrideWith((ref, p) async {
            queries++;
            return const BalanceStatus('需重新连接');
          }),
        ],
        child: const MaterialApp(
            home: Scaffold(
          body: SidebarProviderBalances(collapsed: false),
        )),
      ));
      await tester.pumpAndSettle();
      expect(queries, 1);
      expect(find.text('蜂桥'), findsNothing);
      expect(find.byTooltip(RegExp(r'^为.+充值$')), findsNothing);
      expect(find.text('剩余额度'), findsNothing);
    });
  }

  testWidgets('recharge opens the BeeBridge wallet beside the balance',
      (tester) async {
    final launches = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      launches.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        modelProvidersProvider.overrideWith(() => _BeeOnly('connected')),
        modelCatalogProvider.overrideWith((ref) async => catalog),
        providerBalanceProvider.overrideWith((ref, p) async =>
            const BalanceStatus('', reading: (amount: r'$1.92', depleted: false, kind: '账户余额'))),
      ],
      child: const MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 176, child: SidebarProviderBalances(collapsed: false))),
      ),
    ));
    await tester.pumpAndSettle();
    final amount = tester.getRect(find.text(r'$1.92'));
    final recharge = find.byTooltip('为蜂桥充值');
    expect(find.descendant(of: recharge, matching: find.text('充值')),
        findsOneWidget);
    final button = tester.getRect(recharge);
    expect(button.left, greaterThan(amount.right));
    expect(button.center.dy, closeTo(amount.center.dy, 1));
    await tester.tap(recharge);
    await tester.pump();
    expect(launches, ['https://beeaicloud.com/c-wallet']);
  });

  testWidgets(
      'sidebar only queries enabled visible rows and opens the full list',
      (tester) async {
    final queried = <String>{};
    final launches = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      launches.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(ProviderScope(
        overrides: [
          modelProvidersProvider.overrideWith(_Providers.new),
          modelCatalogProvider.overrideWith((ref) async => catalog),
          providerBalanceProvider.overrideWith((ref, p) async {
            queried.add(p.id);
            if (p.catalogId == 'beebridge') {
              return const BalanceStatus('',
                  reading: (amount: r'-$0.01', depleted: true, kind: '账户余额'));
            }
            if (p.id == '2') {
              return const BalanceStatus('',
                  reading: (amount: '¥45.39', depleted: false, kind: '账户余额'));
            }
            return const BalanceStatus('',
                reading: (amount: '未设限', depleted: null, kind: 'Key 额度'));
          }),
        ],
        child: const MaterialApp(
            home: Scaffold(
                body: Align(
                    alignment: Alignment.bottomLeft,
                    child: SizedBox(
                        width: 176,
                        child: SidebarProviderBalances(collapsed: false)))))));
    await tester.pumpAndSettle();
    expect(queried, {'1', '2', '3'});
    expect(find.text('未设限'), findsOneWidget);
    expect(find.text('深度求索'), findsOneWidget);
    expect(find.text('四字名称'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '充值'), findsNWidgets(3));
    expect(find.text('¥45.39'), findsOneWidget);
    expect(find.text(r'−$0.01'), findsOneWidget);
    expect(find.text('账户余额'), findsNothing);
    final logo = tester.getRect(find.text('深度求索'));
    final amount = tester.getRect(find.text('¥45.39'));
    final action = tester.getRect(find.byTooltip('为深度求索 DeepSeek充值'));
    expect(logo.center.dy, closeTo(amount.center.dy, 1));
    expect(amount.center.dy, closeTo(action.center.dy, 1));
    expect(logo.right, lessThan(amount.left));
    expect(amount.right, lessThan(action.left));
    expect(action.right, tester.getRect(find.byTooltip('为蜂桥充值')).right);
    await tester.tap(find.byTooltip('为深度求索 DeepSeek充值'));
    await tester.pumpAndSettle();
    expect(launches.single, 'https://platform.deepseek.com/top_up');
    await tester.tap(find.byTooltip(RegExp(r'^为.+充值$')).at(2));
    await tester.pumpAndSettle();
    expect(find.text('设置四字名称充值链接'), findsOneWidget);
    await tester.enterText(
        find.byType(TextField), 'https://custom.example/wallet');
    await tester.tap(find.text('保存并打开'));
    await tester.pumpAndSettle();
    expect(launches.last, 'https://custom.example/wallet');
    await tester.tap(find.byTooltip(RegExp(r'^为.+充值$')).at(2));
    await tester.pumpAndSettle();
    expect(launches.where((url) => url == 'https://custom.example/wallet'),
        hasLength(2));
    await tester.tap(find.text('查看全部（4）'));
    await tester.pumpAndSettle();
    expect(queried, {'1', '2', '3', '4'});
    expect(find.text('服务商4'), findsOneWidget);
    final allRecharge = find.descendant(
        of: find.byType(Dialog), matching: find.byTooltip(RegExp(r'^为.+充值$')));
    expect(allRecharge, findsNWidgets(4));
    await tester.tap(allRecharge.last);
    await tester.pumpAndSettle();
    expect(launches.last, 'https://instance.example/relay/console/topup');
    expect(find.text('深度求索 DeepSeek'), findsOneWidget);
    expect(find.text('服务商5'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
