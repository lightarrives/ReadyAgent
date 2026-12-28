import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:readyagent_client/pages/local_workspace/employee_chat_model_picker.dart';
import 'package:readyagent_client/pages/local_workspace/services/employee_model_catalog.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_model_provider.dart';
import 'package:readyagent_client/pages/local_coding_tools/models/local_coding_models.dart';
import 'package:readyagent_client/pages/model_service/models/ai_model_config.dart';
import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/model_service/services/model_service_usage.dart';

void main() {
  for (final engine in ['codex', 'claude']) {
    testWidgets('$engine 切换期间回到数字员工，旧请求和上一服务的菜单不会残留', (tester) async {
      final old = Completer<EmployeeModelCatalog>();
      final cache = EmployeeModelMenuCache();
      var source = '';
      var reads = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: EmployeeChatModelPicker(
          cache: cache, engine: engine, choice: null, enabled: true, onChanged: (_) {},
          load: (_) async {
            reads++;
            if (source.isEmpty) return old.future;
            return EmployeeModelCatalog('$engine:$source', {'shared-id': source});
          },
        )),
      ));
      var previous = '旧模型';
      for (source in ['蜂桥', '其他中转站', '官方']) {
        ModelServiceUsage.notifyEngineChanged(engine);
        await tester.pumpAndSettle();
        if (!old.isCompleted) {
          old.complete(EmployeeModelCatalog('$engine:old', {'old': '旧模型'}));
          await tester.pumpAndSettle();
        }
        expect(find.text(source), findsOneWidget);
        expect(find.text(previous), findsNothing);
        expect(cache.peek(engine)?.source, '$engine:$source');
        previous = source;
      }
      ModelServiceUsage.notifyEngineChanged(engine == 'codex' ? 'claude' : 'codex');
      await tester.pumpAndSettle();
      expect(reads, 4);
    });
  }

  testWidgets('首次展示只读取模型，打开菜单才准备引擎', (tester) async {
    final initial = Completer<EmployeeModelCatalog>();
    final prepared = <String>[];
    var reads = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: EmployeeChatModelPicker(
        engine: 'codex', choice: null, enabled: true, onChanged: (_) {},
        prepareOnOpen: (engine) async {
          prepared.add(engine);
        },
        load: (_) async {
          if (++reads == 1) return initial.future;
          return const EmployeeModelCatalog('codex:cli', {'new': '新模型'});
        },
      )),
    ));
    expect(reads, 1);
    expect(prepared, isEmpty);
    await tester.tap(find.text('正在读取模型…'));
    await tester.pumpAndSettle();
    expect(prepared, ['codex']);
    initial.complete(const EmployeeModelCatalog('codex:cli', {'old': '旧模型'}));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(MenuItemButton, '新模型'), findsOneWidget);
    expect(find.text('旧模型'), findsNothing);
  });

  test('requires the applied revision and a single matching enabled service',
      () {
    const provider = AiProviderConfig(
        id: 'a',
        name: 'A',
        enabled: true,
        baseUrl: 'https://test.invalid/api/',
        models: [
          AiModelConfig(id: '1', modelId: 'model-a', displayName: 'Model A')
        ]);
    const info = {
      'profile_version': 'rev',
      'base_url': 'https://test.invalid/api',
      'model': 'model-a'
    };
    const catalog = ModelCatalog(providers: [], modelsByProviderId: {});
    AiProviderConfig? match(String rev, List<AiProviderConfig> providers) =>
        matchLocalCodingModelProvider(
            LocalCodingVendor.codex, rev, info, catalog, providers);
    expect(match('rev', [provider])?.id, 'a');
    expect(match('older', [provider]), isNull);
    const changed = EmployeeModelCatalog('codex:cli', {'first': '第一项', 'second': '第二项'});
    expect(changed.resolve((source: 'codex:cli', id: 'removed', label: '旧模型')), 'first');
    expect(changed.resolve((source: 'codex:cli', id: 'second', label: '第二项')), 'second');
    expect(
        match('rev', [
          provider,
          AiProviderConfig.fromJson({...provider.toJson(), 'id': 'b'})
        ]),
        isNull);
    expect(match('rev', [provider.copyWith(enabled: false)]), isNull);
  });

  test('空列表或不兼容的接口结果不能覆盖数字员工模型缓存', () {
    for (final vendor in LocalCodingVendor.profileVendors) {
      expect(EmployeeModelCatalog.hasCompatibleModels(vendor, {}), isFalse);
      expect(EmployeeModelCatalog.hasCompatibleModels(vendor, {'gpt-image-1'}), isFalse);
      expect(EmployeeModelCatalog.hasCompatibleModels(vendor, {'gpt-5.5'}),
          vendor == LocalCodingVendor.codex);
      expect(EmployeeModelCatalog.hasCompatibleModels(vendor, {'C7-claude-opus5.5'}), isTrue);
    }
  });

  test('Codex discovers BeeBridge GPT models with a legacy Claude-only list', () {
    const provider = AiProviderConfig(id: 'bee', name: 'BeeBridge', enabled: true,
      baseUrl: 'https://example.test/v1', catalogId: 'beebridge', models: [
        AiModelConfig(id: '1', modelId: 'claude-opus-5-5', displayName: 'Opus'),
        AiModelConfig(id: '2', modelId: 'gpt-disabled', displayName: '', enabled: false),
      ]);
    const ids = {'gpt-5.5', 'claude-opus-5-5', 'gpt-disabled', 'gpt-image-1', '-flag', 'bad id'};
    final menu = EmployeeModelCatalog.fromProvider(LocalCodingVendor.codex,
        provider, 'rev', provider.baseUrl, available: ids);
    expect(menu.models, {'claude-opus-5-5': 'Opus', 'gpt-5.5': 'gpt-5.5'});
    expect(menu.resolve((source: menu.source, id: 'gpt-5.5', label: 'GPT')), 'gpt-5.5');
    for (final vendor in [LocalCodingVendor.claude, LocalCodingVendor.codex]) {
      final limited = EmployeeModelCatalog.fromProvider(vendor,
          vendor == LocalCodingVendor.claude ? provider : provider.copyWith(catalogId: 'custom'),
          'rev', provider.baseUrl, available: ids);
      expect(limited.models.keys, ['claude-opus-5-5']);
    }
  });

  test('Claude picks up new BeeBridge models without reviving disabled or removed IDs', () {
    const provider = AiProviderConfig(id: 'bee', name: 'BeeBridge', enabled: true,
      baseUrl: 'https://example.test', catalogId: 'beebridge', models: [
        AiModelConfig(id: '1', modelId: 'claude-opus-5-5', displayName: 'Opus'),
        AiModelConfig(id: '2', modelId: 'claude-disabled', displayName: '', enabled: false),
        AiModelConfig(id: '3', modelId: 'claude-removed', displayName: ''),
      ]);
    const ids = {'claude-sonnet-5-6', 'claude-opus-5-5', 'claude-opus-5-6',
      'claude-disabled', 'gpt-5', '-claude-flag', 'bad claude-id'};
    final menu = EmployeeModelCatalog.fromProvider(LocalCodingVendor.claude,
        provider, 'rev', provider.baseUrl, available: ids);
    expect(menu.models.keys, ['claude-opus-5-5', 'claude-sonnet-5-6', 'claude-opus-5-6']);
    expect(menu.models['claude-opus-5-5'], 'Opus');
    final other = EmployeeModelCatalog.fromProvider(LocalCodingVendor.claude,
        provider.copyWith(catalogId: 'custom'), 'rev', provider.baseUrl, available: ids);
    expect(other.models.keys, ['claude-opus-5-5']);
  });

  test('BeeBridge exposes enabled versioned Claude models and binds their service', () {
    const provider = AiProviderConfig(id: 'bee', name: 'BeeBridge', enabled: true,
      baseUrl: 'https://example.test/v1', catalogId: 'beebridge', models: [
        AiModelConfig(id: '1', modelId: 'claude-opus-5-5', displayName: 'Opus 5.5'),
        AiModelConfig(id: '2', modelId: 'gpt-other', displayName: ''),
        AiModelConfig(id: '3', modelId: 'claude-haiku-4-5-20251001', displayName: ''),
        AiModelConfig(id: '4', modelId: 'claude-old', displayName: '', enabled: false),
      ]);
    final menu = EmployeeModelCatalog.fromProvider(LocalCodingVendor.claude,
        provider, 'rev1', 'https://example.test');
    expect(menu.models.keys, ['claude-opus-5-5', 'claude-haiku-4-5-20251001']);
    expect(menu.defaultModel, 'claude-opus-5-5');
    for (final vendor in LocalCodingVendor.profileVendors) {
      final active = EmployeeModelCatalog.fromProvider(vendor, provider,
          'new', 'https://example.test', available: {'claude-haiku-4-5-20251001', 'claude-old'});
      expect(active.models.keys, ['claude-haiku-4-5-20251001']);
      expect(active.resolve((source: active.source, id: 'claude-opus-5-5', label: 'old')),
          'claude-haiku-4-5-20251001');
      expect(EmployeeModelCatalog.fromProvider(vendor, provider,
          'new', 'https://example.test', available: {}).models, isEmpty);
    }
    expect(menu.claudeService, (providerId: 'bee', baseUrl: 'https://example.test'));
    expect(menu.contains((source: 'claude:cli', id: 'claude-opus-5-5', label: 'Opus')), isFalse);
    final other = EmployeeModelCatalog.fromProvider(LocalCodingVendor.claude,
        provider.copyWith(catalogId: 'custom'), 'rev2', 'https://other.test');
    expect(other.models.containsKey('gpt-other'), isTrue);
  });

  testWidgets(
      'refreshes on open, selects the wire id, and displays a refresh error',
      (tester) async {
    var calls = 0;
    EmployeeModelChoice? selected;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StatefulBuilder(
                builder: (context, update) => Align(
                    alignment: Alignment.bottomRight,
                    child: EmployeeChatModelPicker(
                        engine: 'codex',
                        choice: selected,
                        enabled: true,
                        load: (_) async {
                          if (++calls > 3) throw StateError('offline');
                          return const EmployeeModelCatalog(
                              'codex:test',
                              {
                                'gateway/model': '测试模型',
                                'gateway/default': '实际默认模型'
                              });
                        },
                        onChanged: (value) =>
                            update(() => selected = value)))))));
    await tester.pumpAndSettle();
    expect(find.text('测试模型'), findsOneWidget);
    await tester.tap(find.text('测试模型'));
    await tester.pumpAndSettle();
    expect(find.text('跟随引擎默认模型'), findsNothing);
    expect(find.text('Codex'), findsNothing);
    expect(
        find.descendant(
            of: find.widgetWithText(MenuItemButton, '测试模型'),
            matching: find.byIcon(Icons.check)),
        findsOneWidget);
    await tester.tap(find.widgetWithText(MenuItemButton, '测试模型'));
    await tester.pumpAndSettle();
    expect(selected?.id, 'gateway/model');
    await tester.tap(find.text('测试模型'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, '实际默认模型'));
    await tester.pumpAndSettle();
    expect(selected?.id, 'gateway/default');
    await tester.tap(find.text('实际默认模型'));
    await tester.pumpAndSettle();
    expect(find.text('读取模型失败，重新打开可重试'), findsOneWidget);
    expect(calls, 4);
  });

  testWidgets('切换员工共用未完成的查询，保留各自选中的模型', (tester) async {
    final cache = EmployeeModelMenuCache();
    final result = Completer<EmployeeModelCatalog>();
    var calls = 0;
    Widget chat(String id, EmployeeModelChoice? choice) => MaterialApp(
      home: EmployeeChatModelPicker(
        key: ValueKey(id),
        cache: cache,
        engine: 'codex',
        enabled: true,
        choice: choice,
        load: (_) {
          calls++;
          return result.future;
        },
        onChanged: (_) => fail('不应修改有效选择'),
      ),
    );
    const second = (source: 'codex:cli', id: 'b', label: '模型乙');
    await tester.pumpWidget(chat('F1', null));
    await tester.pumpWidget(chat('V01', second));
    expect(calls, 1);
    result.complete(
      const EmployeeModelCatalog('codex:cli', {'a': '模型甲', 'b': '模型乙'}),
    );
    await tester.pumpAndSettle();
    expect(find.text('模型乙'), findsOneWidget);
    await tester.pumpWidget(chat('F1', null));
    expect(find.text('模型甲'), findsOneWidget);
    expect(find.text('正在读取模型…'), findsNothing);
    await tester.pumpWidget(chat('V01', second));
    expect(find.text('模型乙'), findsOneWidget);
    expect(calls, 1);
  });

  test('引擎分开缓存，失效前的迟到结果不会污染新服务，失败可以重试', () async {
    final cache = EmployeeModelMenuCache();
    final pending = Completer<EmployeeModelCatalog>();
    final first = cache.read('codex', (_) => pending.future);
    cache.clear();
    const current = EmployeeModelCatalog('codex:bee', {'b': '乙'});
    await cache.read('codex', (_) async => current);
    pending.complete(const EmployeeModelCatalog('codex:cli', {'a': '甲'}));
    await first;
    expect(cache.peek('codex'), same(current));
    expect(cache.peek('claude'), isNull);
    await expectLater(
      cache.read('claude', (_) async => throw StateError('offline')),
      throwsStateError,
    );
    const claude = EmployeeModelCatalog('claude:cli', {'c': '丙'});
    expect(await cache.read('claude', (_) async => claude), same(claude));
    expect(cache.peek('codex'), same(current));
  });

  testWidgets('过期列表先显示已有值，再异步更新，点开菜单强制刷新', (tester) async {
    final cache = EmployeeModelMenuCache(maxAge: Duration.zero);
    final wait = Completer<EmployeeModelCatalog>();
    var calls = 0;
    Widget chat(int id) => MaterialApp(
      home: Scaffold(
        body: EmployeeChatModelPicker(
          key: ValueKey(id),
          cache: cache,
          engine: 'codex',
          enabled: true,
          choice: null,
          load: (_) async {
            calls++;
            if (calls == 2) return wait.future;
            return EmployeeModelCatalog('codex:cli', {'a': '模型$calls'});
          },
          onChanged: (_) {},
        ),
      ),
    );
    await tester.pumpWidget(chat(1));
    await tester.pumpAndSettle();
    await tester.pumpWidget(chat(2));
    expect(find.text('模型1'), findsOneWidget);
    expect(calls, 2);
    wait.complete(const EmployeeModelCatalog('codex:cli', {'a': '模型2'}));
    await tester.pumpAndSettle();
    expect(find.text('模型2'), findsOneWidget);
    await tester.tap(find.text('模型2'));
    await tester.pumpAndSettle();
    expect(calls, 3);
    expect(cache.peek('codex')?.models['a'], '模型3');
  });
}
