import 'package:readyagent_client/pages/model_service/models/ai_endpoint_type.dart';
import 'package:readyagent_client/pages/model_service/services/provider_key_tester.dart';
import 'dart:ui' show PointerDeviceKind;
import 'package:readyagent_client/onboarding/task_guide_target.dart';
import 'dart:async';
import 'dart:io';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexwork/pages/local_coding_tools/local_coding_tools_page.dart';
import 'package:readyagent_client/pages/local_coding_tools/models/local_coding_models.dart';
import 'package:readyagent_client/pages/local_workspace/services/employee_tool_setup.dart';
import 'package:readyagent_client/pages/local_coding_tools/providers/local_coding_tools_provider.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_bridge_client.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/local_coding_tools_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:readyagent_client/pages/local_coding_tools/services/pending_cli_switch.dart';
import 'package:readyagent_client/pages/model_service/services/model_service_store.dart';
import 'package:readyagent_client/pages/model_service/services/model_catalog_loader.dart';
import 'package:readyagent_client/pages/model_service/models/ai_provider_config.dart';
import 'package:readyagent_client/pages/model_service/models/ai_model_config.dart';
import 'package:readyagent_ui/widgets/ui_select.dart';
import 'package:readyagent_ui/widgets/ui_input.dart';
import 'package:readyagent_client/pages/model_service/providers/model_service_providers.dart';
import 'local_coding_api_settings_test.dart' show FakeFactory, FakeSession;

late ModelCatalog _testCatalog;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => _testCatalog = await const ModelCatalogLoader().load());
  testWidgets('手动检测 Codex 时可以独立检测 Claude，完成后分别释放', (tester) async {
    final gates = [Completer<void>(), Completer<void>()];
    var index = -1;
    final service = _FakeOperations(inspect: () async {
      if (index >= 0 && index < gates.length) await gates[index++].future;
      return _snapshot(authorized: true, supportedMethods: const {'verify.execute'});
    });
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    index = 0;
    await tester.tap(find.byTooltip('重新检测').first);
    await tester.pump();
    await tester.tap(find.byTooltip('重新检测').last);
    await tester.pump();
    expect(service.inspectedVendors, [LocalCodingVendor.codex, LocalCodingVendor.claude]);
    final container = ProviderScope.containerOf(tester.element(find.byType(LocalCodingToolsPage)));
    gates.last.complete();
    await tester.pump();
    expect(container.read(localCodingVendorProgressProvider(LocalCodingVendor.claude)), isNull);
    expect(container.read(localCodingVendorProgressProvider(LocalCodingVendor.codex)), isNotNull);
    gates.first.complete();
    await tester.pumpAndSettle();
    expect(container.read(localCodingNoticeProgressProvider), isNull);
    expect(service.inspectCalls, 1);
  });

  testWidgets('启动后和每六小时刷新两个桌面端，重绘不重置计时，网络失败互不影响', (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(authorized: false))
      ..onModelRefresh = (target, _) async {
        if (target == LocalCodingTarget.codexDesktop) throw const SocketException('offline');
      };
    Widget shell(String label) => ProviderScope(
      overrides: [localCodingToolsServiceProvider.overrideWithValue(service)],
      child: MaterialApp(home: DesktopModelUpdates(child: Text(label))),
    );
    const both = [LocalCodingTarget.codexDesktop, LocalCodingTarget.claudeDesktop];
    await tester.pumpWidget(shell('chat'));
    await tester.pumpAndSettle();
    expect(service.modelRefreshes, both);
    await tester.pump(const Duration(hours: 5));
    await tester.pumpWidget(shell('tools'));
    expect(service.modelRefreshes, both);
    await tester.pump(const Duration(hours: 1));
    expect(service.modelRefreshes, [...both, ...both]);
    await tester.pump(const Duration(hours: 6));
    expect(service.modelRefreshes, [...both, ...both, ...both]);
    expect(service.openAppCalls, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(hours: 6));
    expect(service.modelRefreshes, hasLength(6));
  });

  testWidgets('后台发现两个应用新增模型时依次询问，稍后不启动应用', (tester) async {
    final answers = <LocalCodingTarget, bool>{};
    final service = _FakeOperations(inspect: () async => _snapshot(authorized: false))
      ..onModelRefresh = (target, confirm) async {
        answers[target] = await confirm();
      };
    await tester.pumpWidget(ProviderScope(
      overrides: [localCodingToolsServiceProvider.overrideWithValue(service)],
      child: const MaterialApp(home: DesktopModelUpdates(child: SizedBox())),
    ));
    await tester.pumpAndSettle();
    for (final vendor in LocalCodingVendor.profileVendors) {
      expect(find.text('发现新模型，立即重启 ${vendor.displayName}？'), findsOneWidget);
      expect(find.text('稍后'), findsOneWidget);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
    }
    expect(answers, {LocalCodingTarget.codexDesktop: false, LocalCodingTarget.claudeDesktop: false});
    expect(service.openAppCalls, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Claude 官方账号进页和回前台不补装汉化包，也不提示修复', (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: true,
      supportedMethods: const {'install.execute', 'operation.get'},
      claudeHost: LocalCodingComponentState.missing,
      localizedClaude: true,
    ));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(service.installedComponents, isEmpty);
    expect(find.text('修复组件'), findsNothing);
    expect(find.textContaining('中文离线组件'), findsNothing);
  });

  testWidgets('第三方 Claude 缺少汉化组件时只补一次，不重装官方包也不验证模型', (tester) async {
    late final _FakeOperations service;
    service = _FakeOperations(inspect: () async => _snapshot(
      authorized: true,
      supportedMethods: const {'install.execute', 'operation.get'},
      localizedClaude: true,
      desktopCurrentService: LocalCodingCurrentService.readyagent,
      claudeHost: service.installedComponents.isEmpty
          ? LocalCodingComponentState.missing : LocalCodingComponentState.present,
    ));
    service.startInstallResponse = _operation(
      target: LocalCodingTarget.claudeDesktop, kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollResponse = _operation(
      target: LocalCodingTarget.claudeDesktop, kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.succeeded, stage: 'detecting');
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(service.installedComponents, ['claude_desktop:claude_zh_offline']);
    expect(service.installedTargets, isEmpty);
    expect(service.switchedTargets, isEmpty);
    expect(service.verifiedTargets, isEmpty);
    expect(find.text('修复组件'), findsNothing);
  });

  testWidgets('安装后校验失败保留具体原因和本地诊断下载入口', (tester) async {
    const target = LocalCodingTarget.claudeDesktop;
    const code = 'LCT-CLAUDE_DESKTOP-INSTALL-UPGRADE_FAILED';
    const detail = '预期版本 19.9903.1，实际检测到 1.0.0，请检查是否存在多个版本。';
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false, registrationAvailable: false,
      supportedMethods: const {'install.execute', 'operation.get', 'requirements.get', 'diagnostics.get_latest'},
      desktopUiState: LocalCodingToolUiState.notInstalled,
    ));
    service.startInstallResponse = _operation(target: target,
        kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollResponse = _operation(target: target,
        kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.failed, stage: 'detecting',
        errorCode: code, errorDetail: detail);
    service.diagnosticsResponse = const LocalCodingDiagnostics(target: target,
        bridgeVersion: '0.3.0', suggestions: ['重新检测'], kind: 'install',
        stage: 'detecting', errorCode: code, errorDetail: detail);
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('安装桌面端').at(1));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.textContaining(detail), findsWidgets);
    expect(find.textContaining('已保留原版本'), findsNothing);
    await tester.tap(find.text('诊断详情'));
    await tester.pumpAndSettle();
    expect(find.text('下载诊断日志'), findsOneWidget);
    expect(find.text('发送给支持'), findsNothing);
    expect(find.text(detail), findsOneWidget);
  });

  for (final host in [LocalCodingComponentState.missing, LocalCodingComponentState.stale]) {
    testWidgets('进页检测到 Claude 宿主 ${host.name} 时自动补装且不切换账号', (tester) async {
      late final _FakeOperations service;
      service = _FakeOperations(inspect: () async => _snapshot(
        authorized: false, registrationAvailable: false,
        supportedMethods: const {'install.execute', 'operation.get'},
        claudeHost: service.installedComponents.isEmpty ? host : null,
        updateVendor: LocalCodingVendor.claude,
        desktopAvailableVersion: host == LocalCodingComponentState.stale ? '1.46389.5' : '',
      ));
      service.startInstallResponse = _operation(
        target: LocalCodingTarget.claudeDesktop,
        kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running, stage: 'downloading',
      );
      service.pollResponse = _operation(
        target: LocalCodingTarget.claudeDesktop,
        kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.succeeded, stage: 'detecting',
      );
      await _pumpPage(tester, service);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('修复组件'), findsNothing);
      expect(service.installedComponents, ['claude_desktop:claude_code_host']);
      expect(service.registerCalls, 0);
      expect(service.switchedTargets, isEmpty);
      expect(service.verifiedTargets, isEmpty);
      expect(find.text('写入 ReadyAgent 配置'), findsNothing);
    });
  }
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final missing in [LocalCodingTarget.codexDesktop, LocalCodingTarget.claudeCli]) {
    test('员工使用时自动恢复 ${missing.id}，并发操作等待一次安装', () async {
      final vendor = missing.vendor;
      late final _FakeOperations service;
      bool present(LocalCodingTarget target) =>
          target != missing || service.installedTargets.contains(target);
      service = _FakeOperations(inspect: () async => _snapshot(
          authorized: false,
          desktopUiState: present(vendor.desktopTarget)
              ? LocalCodingToolUiState.installedUnmanaged : LocalCodingToolUiState.notInstalled,
          toolUiState: present(vendor.cliTarget)
              ? LocalCodingToolUiState.installedUnmanaged : LocalCodingToolUiState.notInstalled,
          supportedMethods: const {'requirements.get', 'install.execute', 'operation.get'}));
      service.startInstallResponse = _operation(target: missing, kind: LocalCodingOperationKind.install,
          state: LocalCodingOperationState.running, stage: 'downloading');
      service.pollResponse = _operation(target: missing, kind: LocalCodingOperationKind.install,
          state: LocalCodingOperationState.succeeded, stage: 'detecting');
      var opened = 0, closed = 0;
      final container = ProviderContainer(overrides: [
        localCodingToolsServiceProvider.overrideWithValue(service),
        employeeInstallationProbeProvider.overrideWithValue((v) async => present(v.desktopTarget)),
        employeeEngineProbeProvider.overrideWithValue((v) async => present(v.cliTarget)),
        employeeRepairLoadingProvider.overrideWithValue((_) {
          opened++;
          return () { closed++; };
        }),
      ]);
      addTearDown(container.dispose);
      final ensure = container.read(ensureEmployeeToolsProvider);
      await Future.wait([ensure(vendor.name), ensure(vendor.name)]);
      await ensure(vendor.name);
      expect(service.installedTargets, [missing]);
      expect([opened, closed], [1, 1]);
    });
  }

  test('安装程序报告成功但独立 CLI 未能运行时不继续原操作，并关闭进度', () async {
    final service = _FakeOperations(inspect: () async => _snapshot(
        authorized: false, toolUiState: LocalCodingToolUiState.notInstalled,
        supportedMethods: const {'requirements.get', 'install.execute', 'operation.get'}));
    service.startInstallResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.succeeded, stage: 'detecting');
    var closed = false;
    final container = ProviderContainer(overrides: [
      localCodingToolsServiceProvider.overrideWithValue(service),
      employeeInstallationProbeProvider.overrideWithValue((_) async => true),
      employeeEngineProbeProvider.overrideWithValue((_) async => false),
      employeeRepairLoadingProvider.overrideWithValue((_) => () { closed = true; }),
    ]);
    addTearDown(container.dispose);
    await expectLater(container.read(ensureEmployeeToolsProvider)('codex'),
        throwsA(predicate((error) => error.toString().contains('命令行安装后仍无法启动'))));
    expect(closed, isTrue);
    expect(container.read(localCodingToolsProvider).requireValue.batchFor(LocalCodingVendor.codex)!.allSucceeded, isFalse);
  });

  testWidgets('再次打开本地工具会弹出进度并自动补装曾安装的命令行', (tester) async {
    SharedPreferences.setMockInitialValues({'readyagent.local_tools.installed_pair.codex': true});
    late final _FakeOperations service;
    bool installed() => service.installedTargets.contains(LocalCodingTarget.codexCli);
    service = _FakeOperations(inspect: () async => _snapshot(authorized: false,
        targetStates: {LocalCodingTarget.codexCli: installed() ? LocalCodingToolUiState.installedUnmanaged : LocalCodingToolUiState.notInstalled},
        supportedMethods: const {'requirements.get', 'install.execute', 'operation.get'}));
    service.startInstallResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.succeeded, stage: 'detecting');
    await _pumpPage(tester, service, installationProbe: (_) async => installed(),
        engineProbe: (_) async => installed());
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('正在恢复 Codex'), findsOneWidget);
    expect(find.text('查看进度').hitTestable(), findsWidgets);
    expect(service.installedTargets, [LocalCodingTarget.codexCli]);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.textContaining('正在恢复 Codex'), findsNothing);
  });

  testWidgets('统一工具列表在桌面和窄窗口保留入口且无溢出', (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(authorized: false));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    for (final width in [1200.0, 900.0, 790.0, 750.0, 700.0]) {
      tester.view.physicalSize = Size(width, 1400);
      await tester.pumpAndSettle();
      expect(find.text('本地开发工具'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('Claude'), findsOneWidget);
      expect(find.text('打开桌面端'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      if (width >= 750) {
        expect(find.text('工具'), findsOneWidget);
        final codex = find.byKey(const ValueKey('tool-service-codex'));
        final claude = find.byKey(const ValueKey('tool-service-claude'));
        expect(tester.getTopLeft(codex).dx, tester.getTopLeft(claude).dx);
        expect(tester.getTopLeft(find.text('模型服务')).dx, tester.getTopLeft(codex).dx);
      } else {
        expect(find.text('软件状态'), findsWidgets);
      }
    }
  });

  testWidgets('WorkBuddy 显示版本，可添加模型、打开桌面端和恢复原有模型', (tester) async {
    final factory = _WorkBuddyFactory();
    final store = _MenuStore();
    store.providers = const [
      AiProviderConfig(id: 'test', name: '测试服务', enabled: true, keyVerified: true,
        baseUrl: 'https://example.test/v1', models: [
          AiModelConfig(id: '1', modelId: 'text-demo', displayName: 'Text'),
          AiModelConfig(id: '2', modelId: 'text-disabled', displayName: 'Off', enabled: false),
          AiModelConfig(id: '3', modelId: 'text-embedding-demo', displayName: 'Embed'),
        ]),
    ];
    store.keys['test'] = 'fixture';
    final service = _FakeOperations(inspect: () async =>
        _snapshot(authorized: false, supportedMethods: {'workbuddy.models'},
            workBuddy: WorkBuddyStatus.fromJson(await factory.session.workBuddyModels({'action': 'status'}))));
    await _pumpPage(tester, service, apiSettingsSessionFactory: factory, modelStore: store,
        catalog: const ModelCatalog(providers: [], modelsByProviderId: {}));
    await tester.pumpAndSettle();
    final selector = find.byKey(const ValueKey('tool-service-workbuddy'));
    expect(find.text('v5.11.3'), findsOneWidget);
    expect(find.text('打开桌面端'), findsNWidgets(3));
    expect(find.text('正常'), findsNWidgets(2));
    expect(find.text('待检测'), findsOneWidget);
    factory.session.connection = 'unreachable';
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).last);
    await tester.pumpAndSettle();
    expect(find.text('异常'), findsOneWidget);
    expect(find.textContaining('无法连接模型服务'), findsOneWidget);
    factory.session.connection = 'ok';
    await tester.tap(selector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试服务'));
    await tester.pumpAndSettle();
    expect(factory.session.applied!.single['id'], 'text-demo');
    expect(find.text('正常'), findsNWidgets(2));
    expect(find.text('已配置'), findsOneWidget);
    expect(find.text('异常'), findsNothing);
    expect(find.descendant(of: selector, matching: find.text('测试服务')), findsOneWidget);
    await tester.tap(find.text('打开桌面端').last);
    await tester.pumpAndSettle();
    expect(factory.session.opened, isTrue);
    await tester.tap(selector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('WorkBuddy 原有配置'));
    await tester.pumpAndSettle();
    expect(factory.session.applied, isNull);
    tester.view.physicalSize = const Size(700, 1600);
    await tester.pumpAndSettle();
    expect(selector, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('WorkBuddy 仅在打开或选择第三方服务时提示桌面端升级', (tester) async {
    final factory = _WorkBuddyFactory();
    final service = _FakeOperations(inspect: () async => _snapshot(
        authorized: false, supportedMethods: {'workbuddy.models', 'install.execute'},
        workBuddy: WorkBuddyStatus.fromJson({
          ...await factory.session.workBuddyModels({'action': 'status'}),
          'tool': {
            'target_id': 'workbuddy_desktop', 'form_factor': 'desktop',
            'ui_state': 'installed_unmanaged', 'generation': 1, 'next_actions': ['detect'],
            'verification_level': 'l0', 'installed_version': '5.11.3',
            'available_version': '5.12.0', 'update_available': true,
          },
        })));
    await _pumpPage(tester, service, apiSettingsSessionFactory: factory, modelStore: _MenuStore());
    await tester.pumpAndSettle();
    expect(find.textContaining('5.12.0'), findsNothing);
    for (final switching in [false, true]) {
      if (switching) {
        await tester.tap(find.byKey(const ValueKey('tool-service-workbuddy')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('302.AI').last);
      } else {
        await tester.tap(find.text('打开桌面端').last);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(switching ? '升级 WorkBuddy 并切换到302.AI？' : '升级并打开 WorkBuddy？'), findsOneWidget);
      expect(find.text(switching ? '升级并切换' : '升级并打开'), findsOneWidget);
      expect(find.text('5.12.0'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
    }
    expect(factory.session.opened, isFalse);
    expect(factory.session.applied, isNull);
    expect(service.installedTargets, isEmpty);
  });

  testWidgets('Claude 下拉菜单显示具有带前缀模型的自定义中转站，打开菜单不切换', (tester) async {
    final store = _MenuStore();
    const relay = AiProviderConfig(
      id: 'relay', name: '自定义中转站', enabled: true, keyVerified: true,
      baseUrl: 'https://relay.example',
      models: [
        AiModelConfig(id: '1', modelId: 'C7-claude-opus5.5', displayName: 'Opus'),
        AiModelConfig(id: '2', modelId: 'C7-claude-fable5.2', displayName: 'Fable'),
      ],
    );
    store.providers = [...store.providers, relay,
      AiProviderConfig.fromJson({...relay.toJson(), 'id': 'unverified', 'name': '密钥未验证', 'keyVerified': false})];
    final service = _FakeOperations(inspect: () async => _snapshot(authorized: false));
    await _pumpPage(tester, service, modelStore: store);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tool-service-claude')));
    await tester.pumpAndSettle();
    expect(find.text('自定义中转站'), findsOneWidget);
    expect(find.text('密钥未验证'), findsNothing);
    expect(find.text('302.AI'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(service.switchCalls, 0);
  });

  testWidgets('服务菜单只列出已开启服务，新增弹框保存并启用且失败可以重试', (tester) async {
    final store = _MenuStore();
    final service = _FakeOperations(inspect: () async => _snapshot(authorized: false));
    await _pumpPage(tester, service, modelStore: store);
    await tester.pumpAndSettle();
    final selector = find.byKey(const ValueKey('tool-service-codex'));
    expect(tester.getSize(selector).height, 40);
    expect(find.text('工具'), findsOneWidget);
    expect(find.text('操作'), findsOneWidget);
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(find.text('302.AI'), findsOneWidget);
    expect(find.text('BeeBridge'), findsOneWidget);
    expect(find.text('未开启服务'), findsNothing);
    expect(find.text('自定义模型服务'), findsNothing);
    await tester.tap(find.text('添加模型服务'));
    await tester.pumpAndSettle();
    UiInputField field(String key) => tester.widget(find.byKey(ValueKey(key)));
    Finder editor(String key) => find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(TextField));
    expect(field('provider-name').prefixIcon, isNull);
    expect(tester.getTopLeft(find.byKey(const ValueKey('provider-website'))).dy,
      greaterThan(tester.getTopLeft(find.byKey(const ValueKey('provider-base-url'))).dy));
    await tester.enterText(editor('provider-name'), '团队服务');
    await tester.enterText(find.descendant(of: find.byKey(const ValueKey('provider-remark')), matching: find.byType(TextField)), '开发组');
    await tester.enterText(editor('provider-api-key'), 'fixture-private-key');
    await tester.enterText(editor('provider-base-url'), 'https://models.example/v1');
    await tester.enterText(editor('provider-website'), 'https://example.com');
    expect(field('provider-api-key').obscureText, isTrue);
    store.failSave = true;
    await tester.tap(find.text('保存并启用'));
    await tester.pumpAndSettle();
    expect(find.text('保存失败，请重试'), findsOneWidget);
    expect(store.providers, hasLength(3));
    expect(store.keys, isEmpty);
    store.failSave = false;
    await tester.tap(find.text('保存并启用'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider-name')), findsNothing);
    final added = store.providers.singleWhere((p) => p.name == '团队服务');
    expect(added.enabled, isTrue);
    final roundTrip = AiProviderConfig.fromJson(added.copyWith(enabled: true).toJson());
    expect(roundTrip.remark, '开发组');
    expect(roundTrip.website, 'https://example.com');
    expect(added.toJson().toString(), isNot(contains('fixture-private-key')));
    expect(store.keys[added.id], 'fixture-private-key');
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(find.text('团队服务'), findsOneWidget);
    expect(service.switchCalls, 0); // Creating a service does not apply it to an app.
    await tester.tap(find.text('添加模型服务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.providers, hasLength(4));
  });

  for (final vendor in LocalCodingVendor.profileVendors) {
    for (final outcome in ['success', 'writeFailure', 'verifyFailure', 'keyDenied', 'quota',
        'permission', 'noMatch', 'verifyPermission', 'balance', 'leave',
        if (vendor == LocalCodingVendor.claude) 'desktopBalance']) {
      final actionable = outcome == 'keyDenied' || outcome == 'quota';
      final fails = outcome == 'writeFailure' || actionable || outcome == 'permission' || outcome == 'noMatch';
      final verifyFails = outcome == 'verifyFailure' || outcome == 'verifyPermission';
      testWidgets('${vendor.name} 切换只写配置，手动检测、名称回显及重新进入，结果=$outcome', (tester) async {
        rootBundle.clear();
        final store = _MenuStore();
        final claude = vendor == LocalCodingVendor.claude;
        final url = claude ? 'https://api.beeaicloud.com/v1' : 'https://model.example/v1/';
        store.providers = [AiProviderConfig(id: 'bee', name: 'BeeBridge', enabled: true, keyVerified: true,
          catalogId: claude ? 'beebridge' : null, baseUrl: url,
          models: const [AiModelConfig(id: 'm', modelId: 'gpt-demo', displayName: 'Model')])];
        store.keys['bee'] = 'fixture-key';
        final factory = _MetadataFactory();
        final hidePage = ValueNotifier(false);
        if (outcome == 'leave') factory.session.pause = Completer<void>();
        final desktopOnly = outcome == 'desktopBalance';
        final gate = Completer<void>();
        var applied = false;
        var cliVerified = false;
        LocalCodingToolsSnapshot current() => _snapshot(authorized: false,
          insufficientBalance: applied && (outcome == 'balance' || desktopOnly),
          currentService: applied && !desktopOnly ? LocalCodingCurrentService.readyagent : LocalCodingCurrentService.official,
          desktopCurrentService: applied ? LocalCodingCurrentService.readyagent : LocalCodingCurrentService.official,
          desktopGlobalVerificationLevel: 'l1',
          globalVerificationLevel: cliVerified ? 'l3' : 'l1',
          supportedMethods: const {'verify.execute', 'workbuddy.models'},
          workBuddy: WorkBuddyStatus.fromJson({'installation': 'installed_unmanaged',
            'version': '5.11.3', 'connection': 'ok'}));
        final service = _FakeOperations(inspect: () async => current(),
            openApp: (target) async => LocalCodingLaunchResult(
              target: target, state: 'launched', projectName: '',
              modelCatalogStatus: desktopOnly ? 'updated' : 'insufficient_balance',
            ), switchToReadyAgent: (_) async {
          await gate.future;
          if (actionable) {
            final reason = outcome == 'keyDenied' ? 'AUTH-TOKEN_EXPIRED' : 'GATEWAY-QUOTA_EXHAUSTED';
            throw LocalCodingToolsException('LCT-${vendor.desktopTarget.id.toUpperCase()}-$reason',
                outcome == 'keyDenied' ? '密钥无效' : '额度不足');
          }
          if (outcome == 'permission' || outcome == 'noMatch') {
            final reason = outcome == 'permission' ? 'GATEWAY-MODEL_DENIED'
                : claude ? 'CONFIG-NO_CLAUDE_MODELS' : 'CONFIG-CATALOG_NO_MODELS';
            throw LocalCodingToolsException('LCT-${vendor.desktopTarget.id.toUpperCase()}-$reason', '未切换');
          }
          if (fails) throw const LocalCodingToolsException('CONFIG_WRITE_FAILED', '配置写入失败');
          applied = true;
          return current();
        });
        service.startVerifyResponse = _operation(kind: LocalCodingOperationKind.verify,
          state: LocalCodingOperationState.running, stage: 'l1');
        service.pollResponse = _operation(kind: LocalCodingOperationKind.verify,
          state: verifyFails ? LocalCodingOperationState.failed : LocalCodingOperationState.succeeded,
          stage: 'l2', errorCode: verifyFails
              ? 'LCT-${vendor.desktopTarget.id.toUpperCase()}-GATEWAY-${outcome == 'verifyPermission' ? 'MODEL_ACCESS_DENIED' : 'UNREACHABLE'}'
              : '');
        service.pollHandler = () {
          if (service.verifiedTargets.last == LocalCodingTarget.codexCli) {
            cliVerified = true;
            return _operation(target: LocalCodingTarget.codexCli,
              kind: LocalCodingOperationKind.verify,
              state: LocalCodingOperationState.succeeded, stage: 'l3');
          }
          return service.pollResponse!;
        };
        final evidence = <String, bool>{};
        await _pumpPage(tester, service, modelStore: store, apiSettingsSessionFactory: factory,
            hidePage: hidePage, onEvidence: (id, done) => evidence[id] = done);
        await tester.pumpAndSettle();
        expect(service.switchCalls, 0);
        expect(factory.session.saveCalls, 0);
        await _chooseService(tester, vendor, 'BeeBridge');
        final selector = find.byKey(ValueKey('tool-service-${vendor.name}'));
        expect(find.descendant(of: selector, matching: find.text('切换中…')), findsOneWidget);
        expect(find.descendant(of: selector, matching: find.byType(CupertinoActivityIndicator)), findsOneWidget);
        expect(tester.widget<UiSelect<String>>(selector).enabled, isFalse);
        if (outcome == 'leave') {
          for (var i = 0; i < 30 && factory.session.saveCalls == 0; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
            await tester.pump();
          }
          expect(factory.session.saveCalls, 1);
          hidePage.value = true;
          await tester.pumpAndSettle();
          expect(find.byType(LocalCodingToolsPage), findsNothing);
          gate.complete();
          factory.session.pause!.complete();
          await tester.pumpAndSettle();
          expect(service.switchCalls, 1);
          expect(applied, isTrue);
          expect(service.verifiedTargets, isEmpty);
          expect(factory.session.rollbacks, 0);
          return;
        }
        for (var i = 0; i < 20 && service.switchCalls == 0; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
        expect(service.switchCalls, 1);
        expect(find.text('Codex').hitTestable(), findsOneWidget);
        expect(find.text('Claude').hitTestable(), findsOneWidget);
        expect(find.text('WorkBuddy').hitTestable(), findsOneWidget);
        expect(find.text('查看进度'), findsNothing);
        expect(find.textContaining('正在处理，可点击'), findsNothing);
        gate.complete();
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 600));
        }
        await tester.pumpAndSettle();
        expect(find.text('切换中…'), findsNothing);
        expect(tester.widget<UiSelect<String>>(selector).enabled, isTrue);
        expect(tester.widget<UiSelect<String>>(selector).value, fails ? 'official' : 'provider:bee');
        expect(service.verifiedTargets, isEmpty);
        final other = find.byKey(ValueKey('tool-service-${claude ? "codex" : "claude"}'));
        expect(tester.widget<UiSelect<String>>(other).value, 'official');
        expect(tester.widget<UiSelect<String>>(other).enabled, isTrue);
        expect(service.inspectedVendors, [vendor]);
        expect(service.inspectCalls, 1);
        expect(factory.session.rollbacks, fails ? 1 : 0);
        if (outcome == 'balance' || desktopOnly) {
          expect(find.text('余额不足，请充值后使用'), findsOneWidget);
          expect(find.text('打开桌面端'), findsNWidgets(3));
          expect(find.text('修复配置'), findsNothing);
          expect(find.text('异常'), findsNothing);
          await tester.tap(find.text('打开桌面端').at(claude ? 1 : 0));
          await tester.pumpAndSettle();
          expect(service.openedTarget, vendor.desktopTarget);
          expect(service.inspectedVendors, [vendor, vendor]);
          expect(service.inspectCalls, 1);
          expect(service.installedTargets, isEmpty);
          expect(service.verifiedTargets, isEmpty);
          expect(find.text('余额不足，请充值后使用'), desktopOnly ? findsNothing : findsOneWidget);
          if (desktopOnly) {
            // A second catalog warning followed by desktop-only verification.
            final container = ProviderScope.containerOf(tester.element(selector));
            container.read(localCodingBalanceWarningProvider(vendor).notifier).state =
                container.read(localCodingToolsProvider).requireValue.snapshot.expectedProfileVersions[vendor.cliTarget];
            await tester.pump();
            expect(find.text('余额不足，请充值后使用'), findsOneWidget);
          }
          await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).at(claude ? 1 : 0));
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 600));
          }
          await tester.pumpAndSettle();
          expect(find.text('余额不足，请充值后使用'), findsNothing);
          expect(service.switchCalls, 1);
          expect(service.installedTargets, isEmpty);
          expect(service.verifiedTargets, desktopOnly
              ? equals([vendor.desktopTarget]) : contains(vendor.cliTarget));
          expect(service.inspectedVendors.every((v) => v == vendor), isTrue);
        }
        if (verifyFails) {
          await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).at(claude ? 1 : 0));
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 600));
          }
          await tester.pumpAndSettle();
          expect(service.verifiedTargets, contains(vendor.desktopTarget));
          expect(tester.widget<UiSelect<String>>(selector).value, 'provider:bee');
        }
        if (fails && !actionable) {
          expect(find.text('${vendor.displayName} 模型服务切换失败'), findsOneWidget);
          expect(find.text('下载诊断日志'), findsOneWidget);
          expect(find.text(switch (outcome) {
            'permission' => '校验模型权限',
            'noMatch' => '匹配可用模型',
            _ => '写入本地配置',
          }), findsOneWidget);
          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
        } else {
          expect(find.text('下载诊断日志'), findsNothing);
        }
        expect(find.text('WorkBuddy').hitTestable(), findsOneWidget);
        if (outcome == 'verifyFailure') {
          expect(find.text('异常'), findsOneWidget);
          final reason = find.byTooltip(RegExp(r'^无法连接'));
          expect(reason, findsOneWidget);
          final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: Offset.zero);
          await mouse.moveTo(tester.getCenter(reason));
          await tester.pump(const Duration(milliseconds: 500));
          expect(find.textContaining('无法连接'), findsWidgets);
          await mouse.removePointer();
          await tester.pumpAndSettle();
        }
        if (!fails && !verifyFails) {
          expect(evidence['apply.${vendor.name}'], isTrue);
          expect(find.descendant(of: selector, matching: find.text('BeeBridge')), findsOneWidget);
          // Rebuild the page: the name comes from applied global state, not a local optimistic label.
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpPage(tester, service, modelStore: store, apiSettingsSessionFactory: factory);
          await tester.pumpAndSettle();
          expect(tester.widget<UiSelect<String>>(selector).value, 'provider:bee');
          final writesBefore = service.switchCalls;
          final verifiesBefore = service.verifiedTargets.length;
          final preparationsBefore = factory.session.saveCalls;
          await _chooseService(tester, vendor, 'BeeBridge');
          await tester.pumpAndSettle();
          expect(service.switchCalls, writesBefore);
          expect(service.verifiedTargets.length, verifiesBefore);
          expect(factory.session.saveCalls, preparationsBefore);
        }
      });
    }
  }

  testWidgets('安装条件不满足时展示当前值和要求，重检通过才开始安装', (tester) async {
    final service = _FakeOperations(
        inspect: () async => _snapshot(
              authorized: false,
              desktopUiState: LocalCodingToolUiState.notInstalled,
              supportedMethods: const {'requirements.get', 'install.execute'},
            ));
    var allowed = false;
    service.requirementsOverride = (target) async => _requirements(target,
        issues: allowed ? [] : ['UNSUPPORTED_OS', 'INSUFFICIENT_DISK']);
    service.startInstallResponse = _operation(
        kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running,
        stage: 'downloading');
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('安装桌面端').first);
    await tester.pumpAndSettle();
    expect(find.text('暂时无法安装'), findsOneWidget);
    expect(find.text('macOS 13.6'), findsOneWidget);
    expect(find.text('macOS 14.0 及以上'), findsOneWidget);
    expect(find.text('1.00 GB'), findsOneWidget);
    expect(find.text('至少 2.00 GB'), findsOneWidget);
    expect(service.installedTargets, isEmpty);
    expect(service.switchedTargets, isEmpty);
    allowed = true;
    await tester.tap(find.widgetWithText(FilledButton, '重新检测'));
    await tester.pump();
    await tester.pump();
    expect(service.requirementTargets,
        [LocalCodingTarget.codexDesktop, LocalCodingTarget.codexDesktop]);
    expect(service.installedTargets, [LocalCodingTarget.codexDesktop]);
    expect(find.text('暂时无法安装'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('无法读取安装条件时不继续安装，关闭不会改动配置', (tester) async {
    final service = _FakeOperations(
        inspect: () async => _snapshot(
              authorized: false,
              desktopUiState: LocalCodingToolUiState.notInstalled,
              supportedMethods: const {'requirements.get', 'install.execute'},
            ));
    service.requirementsOverride = (_) => Future.error(StateError('offline'));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('安装桌面端').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('无法读取安装条件'), findsOneWidget);
    expect(service.installedTargets, isEmpty);
    await tester.tap(find.widgetWithText(OutlinedButton, '关闭'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法安装'), findsNothing);
    expect(service.installedTargets, isEmpty);
    expect(service.switchCalls, 0);
  });

  testWidgets('取消检查后迟到的成功结果不能触发安装', (tester) async {
    final gate = Completer<LocalCodingRequirements>();
    final service = _FakeOperations(
        inspect: () async => _snapshot(
              authorized: false,
              desktopUiState: LocalCodingToolUiState.notInstalled,
              supportedMethods: const {'requirements.get', 'install.execute'},
            ));
    service.requirementsOverride = (_) => gate.future;
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('安装桌面端').first);
    await tester.pump();
    expect(find.text('正在检查安装条件'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, '关闭'));
    await tester.pumpAndSettle();
    gate.complete(_requirements(LocalCodingTarget.codexDesktop));
    await tester.pumpAndSettle();
    expect(service.installedTargets, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从模型服务菜单取消恢复时保留当前服务', (tester) async {
    final service = _FakeOperations(
        inspect: () async => _snapshot(
            authorized: true,
            currentService: LocalCodingCurrentService.readyagent,
            desktopGlobalVerificationLevel: 'l2'));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('API 设置'), findsNothing);
    expect(find.text('当前服务'), findsNothing);
    expect(find.text('已安装'), findsNWidgets(2));
    final installedColor = tester.widget<Text>(find.text('已安装').first).style!.color!;
    expect(installedColor.g, greaterThan(installedColor.r));
    expect(installedColor.g, greaterThan(installedColor.b));
    await _chooseService(tester, LocalCodingVendor.codex, 'Codex 官方账号');
    await tester.pumpAndSettle();
    expect(find.text('恢复官方配置'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(service.restoreCalls, 0);
    expect(find.text('自定义模型服务'), findsNothing);
  });

  testWidgets('已配置的桌面端从下拉切换服务仍会写入，不能只做验证', (tester) async {
    final service = _FakeOperations(
        inspect: () async => _snapshot(
            authorized: true,
            currentService: LocalCodingCurrentService.readyagent,
            desktopGlobalVerificationLevel: 'l2',
            supportedMethods: const {'verify.execute'}),
        switchToReadyAgent: (_) async => _snapshot(
            authorized: true,
            currentService: LocalCodingCurrentService.readyagent,
            desktopGlobalVerificationLevel: 'l2',
            supportedMethods: const {'verify.execute'}));
    service.startVerifyResponse = _operation(
        kind: LocalCodingOperationKind.verify,
        state: LocalCodingOperationState.running,
        stage: 'l1');
    service.pollResponse = _operation(
        kind: LocalCodingOperationKind.verify,
        state: LocalCodingOperationState.succeeded,
        stage: 'l2');
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    expect(service.verifiedTargets, isEmpty);
    await _configureFromMenu(tester);
    await tester.pumpAndSettle();
    expect(find.text('开始接入'), findsNothing);
    await tester.pump();
    await tester.pump();
    expect(service.switchedTargets, [LocalCodingTarget.codexDesktop]);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(service.verifiedTargets, isEmpty);
    expect(service.installedTargets, isEmpty);
  });

  for (final vendor in LocalCodingVendor.profileVendors) {
    testWidgets('${vendor.name}: 从卡片配置自有模型并只执行桌面配置和本地校验', (tester) async {
      SharedPreferences.setMockInitialValues({});
      rootBundle.clear();
      ModelServiceStore.clearApiKeyMemoryCache();
      final root = Directory.systemTemp.createTempSync('community-tool-flow-');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => root.path);
      addTearDown(() {
        ModelServiceStore.clearApiKeyMemoryCache();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        root.deleteSync(recursive: true);
      });
      const store = ModelServiceStore();
      final claude = vendor == LocalCodingVendor.claude;
      final url =
          claude ? 'https://api.beeaicloud.com/v1' : 'https://model.example/v1';
      await store.saveProviders([
        AiProviderConfig(
          id: 'flow-provider',
          catalogId: claude ? 'beebridge' : null,
          name: '回归模型服务',
          enabled: true, keyVerified: true,
          baseUrl: url,
          models: [
            AiModelConfig(
                id: 'flow-model', modelId: 'gpt-demo', displayName: '回归模型')
          ],
        )
      ]);
      await store.setApiKey('flow-provider', 'fixture-key');
      final factory = FakeFactory();
      final configured = <LocalCodingTarget>{};
      LocalCodingToolsSnapshot current() {
        final base = _snapshot(
            authorized: false,
            currentService: LocalCodingCurrentService.readyagent,
            globalVerificationLevel: 'l3',
            desktopGlobalVerificationLevel: 'l2',
            supportedMethods: const {'verify.execute'});
        final initial = _snapshot(
            authorized: false, supportedMethods: const {'verify.execute'});
        return LocalCodingToolsSnapshot(
            deviceId: base.deviceId,
            environment: base.environment,
            credentialStatus: base.credentialStatus,
            tools: base.tools,
            configurations: {
              for (final t in LocalCodingTarget.profileTargets)
                t: (configured.contains(t) ? base : initial).configurationFor(t)
            },
            expectedProfileVersions: base.expectedProfileVersions,
            registrationAvailable: true,
            supportedMethods: base.supportedMethods);
      }

      final service = _FakeOperations(
          inspect: () async => current(),
          switchToReadyAgent: (target) async {
            expect(factory.session.saved, isNotNull, reason: '先保存模型服务凭据再配置工具');
            configured.add(target);
            return current();
          });
      service.startVerifyResponse = _operation(
          kind: LocalCodingOperationKind.verify,
          state: LocalCodingOperationState.running,
          stage: 'l1');
      service.pollResponse = _operation(
          kind: LocalCodingOperationKind.verify,
          state: LocalCodingOperationState.succeeded,
          stage: 'l3');
      await _pumpPage(tester, service, apiSettingsSessionFactory: factory);
      await tester.pumpAndSettle();
      await _chooseService(tester, vendor, '回归模型服务');
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump();
      for (var i = 0; i < 20 && factory.session.saved == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      expect(find.byKey(const ValueKey('api-settings-model-button')), findsNothing);
      expect(find.text('开始接入'), findsNothing);
      expect(find.text('fixture-key'), findsNothing);
      expect(factory.session.saved, {
        'url': claude ? 'https://api.beeaicloud.com' : url,
        if (!claude) 'desktop_models': ['gpt-demo'],
        'model': 'gpt-demo',
        'key': 'fixture-key',
      });
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      for (var i = 0; i < 12 && service.switchedTargets.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 600));
      }
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(service.switchedTargets,
          vendor.targets.where((t) => t.isDesktop).toList());
      expect(service.verifiedTargets, isEmpty);
      expect(service.registerCalls, 0);
      expect(service.enableCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
  testWidgets('桌面安装授权前置：等待时无百分比，取消不显示安装冲突', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        desktopUiState: LocalCodingToolUiState.notInstalled,
        supportedMethods: const {
          'requirements.get',
          'install.plan',
          'install.execute',
          'operation.get',
          'operation.cancel'
        },
      ),
    );
    service.startInstallResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.running,
      stage: 'authorizing',
      cancellable: true,
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.failed,
      stage: 'authorizing',
      errorCode: 'LCT-CODEX_DESKTOP-INSTALL-AUTHORIZATION_CANCELLED',
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '安装桌面端').first);

    await tester.pump();
    await tester.pump();
    expect(find.text('等待 Windows 管理员授权，请在系统提示中选择“是”'), findsOneWidget);
    expect(find.text('管理员授权'), findsOneWidget);
    expect(find.text('80%'), findsNothing);
    expect(find.text('正在下载安装包...'), findsNothing);
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
    expect(find.text('已取消授权，尚未安装'), findsOneWidget);
    expect(find.text('安装失败'), findsNothing);
    expect(find.textContaining('检测到冲突'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('首次检测保持三行表格，WorkBuddy 返回后才显示完成', (tester) async {
    final completer = Completer<LocalCodingToolsSnapshot>();
    final service = _FakeOperations(inspect: () => completer.future);
    await _pumpPage(tester, service);

    final selectors = ['codex', 'claude', 'workbuddy']
        .map((name) => find.byKey(ValueKey('tool-service-$name'))).toList();
    final initialPositions = selectors.map(tester.getCenter).toList();
    expect(initialPositions.map((p) => p.dx).toSet(), hasLength(1));
    expect(find.text('软件状态'), findsNothing);
    expect(find.text('正在检测'), findsOneWidget);
    expect(find.text('打开桌面端'), findsNWidgets(3));
    for (final button in tester.widgetList<FilledButton>(find.byType(FilledButton))) {
      expect(button.onPressed, isNull);
    }

    final container = ProviderScope.containerOf(tester.element(find.byType(LocalCodingToolsPage)));
    container.read(localCodingInspectProgressProvider.notifier).state = LocalCodingInspectProgress(
      steps: LocalCodingInspectStep.plan(network: true, workBuddy: true),
      completed: 8,
      snapshot: _snapshot(authorized: true, supportedMethods: {'workbuddy.models'}),
    );
    await tester.pump();
    expect(find.textContaining('WorkBuddy 检查桌面端与服务连接 9/9'), findsOneWidget);
    expect(find.text('检测完成'), findsNothing);
    expect(find.text('正常'), findsNWidgets(2));
    expect(selectors.map(tester.getCenter).toList(), initialPositions);

    completer.complete(_snapshot(authorized: true, supportedMethods: {'workbuddy.models'},
        workBuddy: WorkBuddyStatus.fromJson({'installation': 'installed_unmanaged',
          'version': '5.11.3', 'connection': 'ok'})));
    await tester.pumpAndSettle();
    expect(find.text('正在检测'), findsNothing);
    expect(find.text('检测完成'), findsOneWidget);
    expect(find.text('已安装'), findsNWidgets(3));
    expect(find.text('正常'), findsNWidgets(3));
    expect(find.text('v5.11.3'), findsOneWidget);
    expect(selectors.map(tester.getCenter).toList(), initialPositions);
    expect(find.byTooltip(RegExp('^(重新检测|深度检测)')), findsNWidgets(3));
  });

  testWidgets('检测过程可视化 · 重新检测时卡片保留,已读完的卡填新结果,正在查的卡行尾显示检测中', (tester) async {
    final service =
        _FakeOperations(inspect: () async => _snapshot(authorized: true));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
        tester.element(find.byType(LocalCodingToolsPage)));

    // Codex 已读完安装与配置、还差网络检查;当前在查 Claude 命令行。
    container.read(localCodingInspectProgressProvider.notifier).state =
        LocalCodingInspectProgress(
      steps: LocalCodingInspectStep.plan(network: true),
      completed: 4,
      snapshot: _snapshot(authorized: true),
    );
    await tester.pump();

    // 进度浮在顶部(滚到哪张卡都看得到),说明行保持固定文字。
    expect(find.text('正在检测'), findsOneWidget);
    expect(find.textContaining('Claude 检查命令行 5/8'), findsOneWidget);
    expect(find.text('安装、检测并配置本机 AI 编程工具'), findsNothing);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Claude'), findsOneWidget);
    expect(find.text('已安装'), findsNWidgets(2));
    // 检测期间两张卡均保持检测态，不展示旧的正常状态。
    expect(find.text('检测中'), findsNWidgets(2));
    // 没轮到的卡不解释(2026-09-20 用户反馈:Codex 卡写"等待 Claude 检测完成…",
    // 读起来像 Codex 依赖 Claude / 卡住了;这种状态一闪而过,"稍后…"同样多余)。
    expect(find.text('检测中…'), findsNothing);
    expect(find.textContaining('等待'), findsNothing);
    expect(find.textContaining('稍后'), findsNothing);
    expect(find.text('正在检查命令行…'), findsNothing);

    // 还没轮到的卡:Codex 在查命令行,Claude 一步没做。
    container.read(localCodingInspectProgressProvider.notifier).state =
        LocalCodingInspectProgress(
      steps: LocalCodingInspectStep.plan(network: true),
      completed: 1,
      snapshot: _snapshot(authorized: true),
    );
    await tester.pump();
    expect(find.text('检测中…'), findsNothing);
    expect(find.textContaining('等待'), findsNothing);
    expect(find.textContaining('稍后'), findsNothing);

    // 最后的网络与代理检查两个工具都用得上,顶部不再写成"Codex 检查网络与代理"。
    container.read(localCodingInspectProgressProvider.notifier).state =
        LocalCodingInspectProgress(
      steps: LocalCodingInspectStep.plan(network: true),
      completed: 7,
      snapshot: _snapshot(authorized: true),
    );
    await tester.pump();
    expect(find.textContaining('检查网络与代理 8/8'), findsOneWidget);
    expect(find.textContaining('Codex 检查网络与代理'), findsNothing);
    expect(find.text('正在检查网络与代理…'), findsNothing);

    container.read(localCodingInspectProgressProvider.notifier).state =
        LocalCodingInspectProgress(
      steps: LocalCodingInspectStep.plan(network: true),
      completed: 4,
      snapshot: _snapshot(authorized: true),
    );
    await tester.pump();
    // 检测中不给操作:底部按钮换成检测步骤,行尾链接隐藏。
    expect(find.text('重新配置'), findsNothing);
    expect(find.text('重新检测'), findsNothing);

    container.read(localCodingInspectProgressProvider.notifier).state = null;
    await tester.pumpAndSettle();
    expect(find.text('正在检测'), findsNothing);
    expect(find.text('检测完成'), findsOneWidget);
    expect(find.text('安装、检测并配置本机 AI 编程工具'), findsNothing);
    expect(find.text('检测中'), findsNothing);
    expect(find.text('重新配置'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(find.byTooltip(RegExp('^(重新检测|深度检测)')), findsNWidgets(2));

    // 全部完成 3 秒后淡出。
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('检测完成'), findsNothing);
  });

  testWidgets('missing profiles hides configuration action but keeps 打开', (tester) async {
    final service = _FakeOperations(
      inspect: () async =>
          _snapshot(authorized: false, registrationAvailable: false),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    // 2026-09-15 · 不再是页面顶部横幅:两张卡灰掉的切换按钮旁各有一句说明。
    expect(find.text('当前环境暂未开放自定义模型 API，可先安装并使用官方服务'), findsNWidgets(2));
    expect(find.text('重新配置'), findsNothing);
    final open = tester.widget<FilledButton>(find.ancestor(
      of: find.text('打开桌面端').first,
      matching: find.byType(FilledButton),
    ));
    expect(open.onPressed, isNotNull);
  });

  for (final missingDesktop in [false, true]) {
    testWidgets(
        'unsafe configuration keeps cards and blocks writes (missing desktop: $missingDesktop)',
        (tester) async {
      final base = _snapshot(
        authorized: true,
        desktopUiState: missingDesktop
            ? LocalCodingToolUiState.notInstalled
            : LocalCodingToolUiState.installedUnmanaged,
      );
      final snapshot = LocalCodingToolsSnapshot(
        deviceId: base.deviceId,
        environment: base.environment,
        credentialStatus: base.credentialStatus,
        tools: base.tools,
        configurations: {
          ...base.configurations,
          for (final target in LocalCodingVendor.codex.targets)
            target: LocalCodingConfigurationStatus.fromJson({
              'target_id': target.id,
              'state': 'conflict',
              'verification_level': 'l0',
              'current_service': 'unknown',
              'error_code': 'LCT-${target.id.toUpperCase()}-CONFIG-UNSAFE_PATH',
              'next_actions': ['inspect'],
            }),
        },
        expectedProfileVersions: base.expectedProfileVersions,
        registrationAvailable: base.registrationAvailable,
        supportedMethods: base.supportedMethods,
      );
      final service = _FakeOperations(inspect: () async => snapshot);
      await _pumpPage(tester, service);
      await tester.pumpAndSettle();
      expect(find.text('Codex'), findsOneWidget);
      expect(find.text('Claude'), findsOneWidget);
      expect(find.byTooltip(RegExp(r'^配置不可访问(?:\n|$)')), findsOneWidget);
      expect(find.text('无法判断'), findsOneWidget);
      expect(find.text('自定义配置'), findsNothing);
      expect(find.textContaining('配置目录权限或链接不满足安全要求'), findsOneWidget);
      expect(
        find.text(missingDesktop ? '未安装' : '已安装'),
        missingDesktop ? findsOneWidget : findsNWidgets(2),
      );
      expect(
          find.text('安装桌面端'), missingDesktop ? findsOneWidget : findsNothing);
      expect(find.text('重新配置'), findsNothing);
      expect(find.text('修复配置'), findsNothing);
      expect(service.switchCalls, 0);
      expect(service.enableCalls, 0);
      await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
      await tester.pumpAndSettle();
      expect(service.inspectCalls, 1);
      expect(service.inspectedVendors, [LocalCodingVendor.codex]);
      expect(service.switchCalls, 0);
    });
  }

  testWidgets('CLI 检测超时不显示损坏或触发修复安装', (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false,
      toolErrorCode: 'LCT-CODEX_CLI-DETECT-TIMEOUT',
      targetStates: const {
        LocalCodingTarget.codexCli: LocalCodingToolUiState.unsupported,
      },
    ));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('CLI 检测超时'), findsOneWidget);
    expect(find.textContaining('损坏'), findsNothing);
    expect(find.text('修复安装'), findsNothing);
    expect(service.installedTargets, isEmpty);
  });

  testWidgets('Codex CLI distinguishes a desktop launcher from an unknown path',
      (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false,
      toolErrorCode: 'LCT-CODEX_CLI-DETECT-BUNDLED_LAUNCHER',
      targetStates: const {
        LocalCodingTarget.codexCli: LocalCodingToolUiState.unsupported,
        LocalCodingTarget.claudeCli: LocalCodingToolUiState.notInstalled,
      },
    ));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('CLI 指向桌面端'), findsOneWidget);
    expect(find.text('CLI 安装路径未通过校验'), findsNothing);
    await _configureFromMenu(tester);
    await tester.pumpAndSettle();
    expect(service.switchedTargets, [LocalCodingTarget.codexDesktop]);
    expect(service.installedTargets, isNot(contains(LocalCodingTarget.codexCli)));
  });

  testWidgets('guide uses desktop detection independently of CLI readiness',
      (tester) async {
    final evidence = <String, bool>{};
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false,
      toolErrorCode: 'LCT-CODEX_CLI-DETECT-UNTRUSTED_PATH',
      targetStates: const {
        LocalCodingTarget.codexCli: LocalCodingToolUiState.unsupported,
        LocalCodingTarget.claudeCli: LocalCodingToolUiState.notInstalled,
      },
    ));
    await _pumpPage(tester, service, onEvidence: (id, done) => evidence[id] = done);
    await tester.pumpAndSettle();
    expect(find.text('CLI 安装路径未通过校验'), findsOneWidget);
    expect(evidence['install.codex'], isTrue);
    expect(evidence['install.claude'], isTrue);
  });

  testWidgets('inspection error provides a visible retry action',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => throw const LocalCodingToolsException(
        'LCT-BRIDGE-INSPECT_FAILED',
        '检测失败，请重试',
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('检测失败，请重试'), findsOneWidget);
    expect(find.text('重新检测'), findsOneWidget);
    expect(service.inspectCalls, 1);
  });

  testWidgets('整页检测失败显示本地连接组件给出的原因,不再统一成"检测失败，请重试"', (tester) async {
    final service = _FakeOperations(
      inspect: () async => throw const LocalCodingBridgeException(
        'rpc_timeout',
        '本地连接组件响应超时，请重试',
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('本地连接组件响应超时，请重试'), findsOneWidget);
    expect(find.text('检测失败，请重试'), findsNothing);
    expect(find.text('重新检测'), findsOneWidget);
  });

  testWidgets('契约 §2.7 · 某个形态的检测结果读不懂:只有这张卡显示检测异常,另一张卡照常', (tester) async {
    final base = _snapshot(authorized: false);
    final snapshot = LocalCodingToolsSnapshot(
      deviceId: base.deviceId,
      environment: base.environment,
      credentialStatus: base.credentialStatus,
      tools: {
        ...base.tools,
        for (final target in LocalCodingVendor.codex.targets)
          target: LocalCodingToolState.unreadable(target),
      },
      configurations: base.configurations,
      expectedProfileVersions: base.expectedProfileVersions,
      registrationAvailable: base.registrationAvailable,
      supportedMethods: base.supportedMethods,
    );
    final service = _FakeOperations(inspect: () async => snapshot);
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    // Codex 卡:角标与软件状态都是"检测异常",不给打开 / 切换。
    expect(find.text('检测异常'), findsOneWidget);
    expect(find.text('暂不支持'), findsNothing);
    expect(find.textContaining('ReadyAgent 没能读懂这一项的检测结果'), findsOneWidget);
    // Claude 卡照常显示并可打开。
    expect(find.text('Claude'), findsOneWidget);
    expect(find.text('打开桌面端'), findsOneWidget);

    await tester.tap(find.text('查看原因'));
    await tester.pumpAndSettle();
    expect(find.text('Codex 桌面端 检测异常'), findsOneWidget);
    expect(find.textContaining('ReadyAgent 与本地连接组件版本不一致'), findsOneWidget);
    expect(find.text('错误码：LCT-CODEX_DESKTOP-DETECT-RESULT_UNREADABLE'),
        findsOneWidget);
  });

  for (final fails in [false, true]) {
    testWidgets('打开桌面端仅成功后报告新手任务证据，失败=$fails', (tester) async {
      final gate = Completer<void>();
      final evidence = <String>[];
      final service = _FakeOperations(inspect: () async => _snapshot(authorized: true),
        openApp: (target) async {
          await gate.future;
          if (fails) throw const LocalCodingToolsException('LAUNCH_FAILED', '无法打开桌面端');
          return LocalCodingLaunchResult(target: target, state: 'launched', projectName: '');
        });
      await _pumpPage(tester, service, onEvidence: (id, complete) {
        if (complete && id.startsWith('open.')) evidence.add(id);
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开桌面端').first);
      await tester.pump();
      expect(evidence, isEmpty);
      gate.complete();
      await tester.pumpAndSettle();
      expect(evidence, fails ? isEmpty : ['open.codex']);
    });
  }

  for (final vendor in LocalCodingVendor.profileVendors) {
    for (final restart in [false, true]) {
      testWidgets('${vendor.displayName} 运行时发现新模型，等待用户选择重启或稍后，restart=$restart', (tester) async {
        final service = _FakeOperations(
          inspect: () async => _snapshot(authorized: true),
          openApp: (target) async => LocalCodingLaunchResult(
            target: target, state: 'launched', projectName: '',
            modelCatalogStatus: restart ? 'restarted' : 'deferred',
          ),
        )..offerRestart = true;
        await _pumpPage(tester, service);
        await tester.pumpAndSettle();
        expect(find.text('立即重启'), findsNothing);
        await tester.tap(find.text('打开桌面端').at(vendor == LocalCodingVendor.codex ? 0 : 1));
        await tester.pumpAndSettle();
        expect(find.text('发现新模型，立即重启 ${vendor.displayName}？'), findsOneWidget);
        expect(service.restartChoice, isNull);
        await tester.tap(find.text(restart ? '立即重启' : '稍后'));
        await tester.pumpAndSettle();
        expect(service.restartChoice, restart);
        expect(find.text('立即重启'), findsNothing);
        expect(find.textContaining('新模型将在下次'), restart ? findsNothing : findsOneWidget);
      });
    }
  }

  testWidgets('Codex 每次打开返回最新的同步提示，无变化时清除旧提示', (tester) async {
    final statuses = ['updated', 'cached', ''];
    final service = _FakeOperations(
      inspect: () async => _snapshot(authorized: true),
      openApp: (target) async => LocalCodingLaunchResult.fromJson({
        'target_id': 'codex_desktop',
        'state': 'launched',
        'model_catalog_status': statuses.removeAt(0),
      }),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('打开桌面端').first);
      await tester.pumpAndSettle();
      expect(find.textContaining('完全退出 Codex'), i == 0 ? findsOneWidget : findsNothing);
      expect(find.textContaining('已沿用上次的列表'), i == 1 ? findsOneWidget : findsNothing);
    }
  });

  for (final (vendor, reason, stage) in [
    (LocalCodingVendor.codex, 'CATALOG_ACCESS_DENIED', '校验模型权限'),
    (LocalCodingVendor.codex, 'CATALOG_NO_MODELS', '匹配可用模型'),
    (LocalCodingVendor.claude, 'MODEL_ACCESS_DENIED', '校验模型权限'),
    (LocalCodingVendor.claude, 'NO_CLAUDE_MODELS', '匹配可用模型'),
    (LocalCodingVendor.claude, 'MODELS_NOT_CONFIGURED', '匹配可用模型'),
  ]) {
    testWidgets('${vendor.name} 打开桌面端时 $reason 可下载诊断日志', (tester) async {
      final service = _FakeOperations(inspect: () async => _snapshot(authorized: true),
        openApp: (target) async {
          expect(target, vendor.desktopTarget);
          throw LocalCodingToolsException('LCT-${target.id.toUpperCase()}-LAUNCH-$reason', '无法打开');
        });
      await _pumpPage(tester, service);
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开桌面端').at(vendor == LocalCodingVendor.codex ? 0 : 1));
      await tester.pumpAndSettle();
      expect(find.text(stage), findsOneWidget);
      expect(find.text(reason), findsOneWidget);
      expect(find.text('下载诊断日志'), findsOneWidget);
      expect(find.text('更换模型服务'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('下载诊断日志'), findsNothing);
    });
  }

  testWidgets('Claude 模型列表暂不可用时显示原因并支持重试', (tester) async {
    var attempts = 0;
    final service = _FakeOperations(inspect: () async => _snapshot(authorized: true),
      openApp: (target) async {
        expect(target, LocalCodingTarget.claudeDesktop);
        if (++attempts == 1) {
          throw const LocalCodingToolsException('LCT-CLAUDE_DESKTOP-LAUNCH-MODEL_LIST_UNAVAILABLE', '暂时无法获取 Claude 模型列表');
        }
        return LocalCodingLaunchResult(target: target, state: 'launched', projectName: '');
      });
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开桌面端').at(1));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法获取 Claude 模型列表'), findsOneWidget);
    expect(find.text('更换模型服务'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('暂时无法打开 Claude'), findsNothing);
  });

  testWidgets('直接打开桌面端，不打开命令行、不选项目', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(authorized: false),
      openApp: (target) async => LocalCodingLaunchResult(
        target: target,
        state: 'launched',
        projectName: target.isDesktop ? '' : '~',
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('打开 CLI'), findsNothing);
    await tester.tap(find.text('打开桌面端').first);
    await tester.pumpAndSettle();
    expect(service.openAppCalls, 1);
    expect(service.openedTarget, LocalCodingTarget.codexDesktop);
    expect(service.launchCalls, 0);
  });

  testWidgets('切换服务重新读取版本目录；用户取消升级后保留原服务', (tester) async {
    var published = false;
    final service = _FakeOperations(inspect: () async => _snapshot(
        authorized: false,
        desktopAvailableVersion: published ? '26.999.1' : '',
        availableVersion: published ? '0.154.0' : ''));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    published = true;
    await _configureFromMenu(tester, expectUpgrade: true);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('升级 Codex 并切换到测试服务？'), findsOneWidget);
    expect(find.text('26.999.1'), findsOneWidget);
    expect(find.text('0.154.0'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(service.switchCalls, 0);
    expect(service.installedTargets, isEmpty);
  });

  testWidgets('Claude 打开和切换只列实际升级的 CLI，使用所选服务名称', (tester) async {
    final store = _MenuStore()..providers = const [
      AiProviderConfig(id: 'my-relay', catalogId: 'beebridge', name: '研发专线',
        enabled: true, keyVerified: true, baseUrl: 'https://api.beeaicloud.com/v1',
        models: [AiModelConfig(id: 'm', modelId: 'claude-demo', displayName: 'Demo')]),
    ];
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false, updateVendor: LocalCodingVendor.claude, availableVersion: '2.1.264',
      supportedMethods: {'install.execute'},
    ));
    await _pumpPage(tester, service, modelStore: store);
    await tester.pumpAndSettle();
    for (final switching in [false, true]) {
      if (switching) {
        await _chooseService(tester, LocalCodingVendor.claude, '研发专线');
      } else {
        await tester.tap(find.text('打开桌面端').last);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(switching ? '升级 Claude 并切换到研发专线？' : '升级并打开 Claude？'), findsOneWidget);
      expect(find.text(switching ? '升级并切换' : '升级并打开'), findsOneWidget);
      expect(find.text('Claude Code CLI'), findsOneWidget);
      expect(find.text('2.1.264'), findsOneWidget);
      expect(find.text('Claude 桌面端'), findsNothing);
      expect(find.textContaining('请先完全退出'), findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
    expect(service.installedTargets, isEmpty);
    expect(service.openAppCalls, 0);
    expect(service.switchCalls, 0);
  });

  testWidgets('Claude 从 888api 切到蜂桥时同步已接入且无升级的 CLI 和桌面端', (tester) async {
    rootBundle.clear();
    final store = _MenuStore()..providers = const [
      AiProviderConfig(id: 'old', name: '888api', enabled: true, keyVerified: true,
        baseUrl: 'https://old.example',
        models: [AiModelConfig(id: 'old', modelId: 'C7-claude-opus5.5', displayName: 'Old')]),
      AiProviderConfig(id: 'bee', catalogId: 'beebridge', name: '蜂桥', enabled: true,
        keyVerified: true, baseUrl: 'https://api.beeaicloud.com/v1',
        models: [AiModelConfig(id: 'new', modelId: 'claude-haiku-4-5', displayName: 'New')]),
    ];
    store.keys['bee'] = 'fixture-key';
    const cli = LocalCodingTarget.claudeCli;
    const desktop = LocalCodingTarget.claudeDesktop;
    final factory = _MetadataFactory();
    factory.session.values[cli] = {
      'base_url': 'https://old.example', 'model': 'C7-claude-opus5.5',
      'profile_version': 'old', 'key_configured': true,
    };
    LocalCodingToolsSnapshot current() => _snapshot(authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3', desktopGlobalVerificationLevel: 'l2',
        supportedMethods: const {'verify.execute', 'operation.get'});
    final service = _FakeOperations(inspect: () async => current(),
        switchToReadyAgent: (_) async => current());
    service.startVerifyResponse = _operation(target: cli,
        kind: LocalCodingOperationKind.verify, state: LocalCodingOperationState.running, stage: 'l1');
    service.pollHandler = () => _operation(target: service.verifiedTargets.last,
        kind: LocalCodingOperationKind.verify, state: LocalCodingOperationState.succeeded,
        stage: service.verifiedTargets.last == cli ? 'l3' : 'l2');
    await _pumpPage(tester, service, modelStore: store, apiSettingsSessionFactory: factory);
    await tester.pumpAndSettle();
    await _chooseService(tester, LocalCodingVendor.claude, '蜂桥');
    for (var i = 0; i < 100 && service.switchedTargets.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(factory.session.values[cli]?['base_url'], 'https://api.beeaicloud.com');
    expect(service.switchedTargets, [cli, desktop]);
    expect(service.verifiedTargets, isEmpty);
    expect(service.installedTargets, isEmpty);
    expect(find.text('升级并切换'), findsNothing);
    expect(find.text('切换中…'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('Claude 升级并切换在 CLI 检测中断后保留已确认的接入记录', (tester) async {
    rootBundle.clear();
    final store = _MenuStore()..providers = const [
      AiProviderConfig(id: 'relay', catalogId: 'beebridge', name: '研发专线',
        enabled: true, keyVerified: true, baseUrl: 'https://api.beeaicloud.com/v1',
        models: [AiModelConfig(id: 'm', modelId: 'claude-demo', displayName: 'Demo')]),
    ];
    store.keys['relay'] = 'fixture-key';
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false, updateVendor: LocalCodingVendor.claude, availableVersion: '2.1.346',
      supportedMethods: {'install.execute', 'verify.execute'},
    ));
    service.startInstallResponse = _operation(target: LocalCodingTarget.claudeCli,
      kind: LocalCodingOperationKind.install, state: LocalCodingOperationState.running,
      stage: 'installing');
    service.pollResponse = _operation(target: LocalCodingTarget.claudeCli,
      kind: LocalCodingOperationKind.install, state: LocalCodingOperationState.failed,
      stage: 'detecting', errorCode: 'LCT-CLAUDE_CLI-INSTALL-ADOPT_FAILED');
    await _pumpPage(tester, service, modelStore: store,
        apiSettingsSessionFactory: _MetadataFactory());
    await tester.pumpAndSettle();
    await _chooseService(tester, LocalCodingVendor.claude, '研发专线');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(await PendingCliSwitch.load(LocalCodingVendor.claude), isNull);
    await tester.tap(find.text('升级并切换'));
    for (var i = 0; i < 100 && service.installedTargets.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(find.textContaining('LCT-CLAUDE_CLI-INSTALL-ADOPT_FAILED'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('batch-progress-close')));
    await tester.pumpAndSettle();
    expect(service.installedTargets, [LocalCodingTarget.claudeCli]);
    final pending = await PendingCliSwitch.load(LocalCodingVendor.claude);
    expect(pending?.profile, 'claude_cli-v1');
    expect(pending?.version, '2.1.346');
    expect(pending?.revision, 'original-config');
    expect(await PendingCliSwitch.load(LocalCodingVendor.codex), isNull);
  });

  testWidgets('同版本 Claude 普通版在打开时提示补齐工作区', (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false,
      updateVendor: LocalCodingVendor.claude,
      desktopAvailableVersion: '1.46388.4',
      supportedMethods: {'install.execute'},
    ));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开桌面端').last);
    await tester.pumpAndSettle();
    expect(find.text('补齐工作区并打开 Claude？'), findsOneWidget);
    expect(find.text('完整离线版'), findsOneWidget);
    expect(find.text('补齐并打开'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(service.installedTargets, isEmpty);
    expect(service.openAppCalls, 0);
  });

  testWidgets('下拉切换服务: 直接写入并验证桌面端配置，不弹确认框', (tester) async {
    final switchedTargets = <LocalCodingTarget>{};
    LocalCodingToolsSnapshot current() =>
        switchedTargets.contains(LocalCodingTarget.codexDesktop)
            ? _snapshot(
                authorized: true,
                currentService: LocalCodingCurrentService.readyagent,
                globalVerificationLevel: 'l3',
                desktopGlobalVerificationLevel: 'l2',
                supportedMethods: const {'verify.execute'},
              )
            : switchedTargets.contains(LocalCodingTarget.codexCli)
                ? _snapshot(
                    authorized: true,
                    currentService: LocalCodingCurrentService.readyagent,
                    desktopCurrentService: LocalCodingCurrentService.official,
                    globalVerificationLevel: 'l3',
                    supportedMethods: const {'verify.execute'},
                  )
                : _snapshot(authorized: false);
    final service = _FakeOperations(
      inspect: () async => current(),
      switchToReadyAgent: (target) async {
        switchedTargets.add(target);
        return current();
      },
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.succeeded,
      stage: 'l3',
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('接入自定义模型 API 后使用你填写的模型服务'), findsNothing);
    await _configureFromMenu(tester);
    await tester.pumpAndSettle();

    expect(find.text('开始接入'), findsNothing);
    expect(find.byKey(const ValueKey('api-settings-model-button')), findsNothing);
    expect(service.switchCalls, 1);
    expect(service.switchedTargets, [LocalCodingTarget.codexDesktop]);
    expect(find.text('正在接入 Codex'), findsNothing);
    expect(service.installedTargets, isEmpty);
    expect(service.lastVerifyScope, isNull);

    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(service.switchCalls, 1);
    expect(service.switchedTargets, [LocalCodingTarget.codexDesktop]);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    expect(find.text('正在接入 Codex'), findsNothing);
    expect(find.text('已切换为 测试服务'), findsOneWidget);
    // 配置只在进程启动时读:提示第二行说清已打开的会话要重开(2026-09-17)。
    expect(find.text('正在检测'), findsNothing);
    // 2026-09-15 · 完成提示是顶部浮动通知:成功 3 秒后自动淡出并从页面状态清掉。
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('接入完成，Codex 已可以使用自定义模型 API'), findsNothing);
    expect(find.text('正常'), findsNWidgets(2));
    expect(find.text('自定义模型服务'), findsNothing);
    expect(find.text('恢复官方配置'), findsNothing);
    // 2026-09-14 卡片改版:恢复官方配置是「当前服务」行尾的文字链接,不再是按钮。
    expect(find.widgetWithText(TextButton, '恢复官方配置'), findsNothing);
    expect(find.text('重新配置'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(service.startVerifyCalls, 0);
    final windows = Theme.of(tester.element(find.text('Codex'))).platform == TargetPlatform.windows;
    final hint = find.textContaining('仅关闭窗口可能仍会使用原服务');
    expect(hint, windows ? findsOneWidget : findsNothing);
    if (windows) {
      await tester.tap(find.byTooltip('关闭提示'));
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
    }
  }, variant: const TargetPlatformVariant({TargetPlatform.windows, TargetPlatform.macOS}));

  testWidgets('恢复官方服务只刷新目标卡，保留其他服务状态', (tester) async {
    var restored = false;
    final gate = Completer<void>();
    final service = _FakeOperations(
      inspect: () async => restored
          ? _snapshot(authorized: true)
          : _snapshot(
              authorized: true,
              currentService: LocalCodingCurrentService.readyagent,
              globalVerificationLevel: 'l3',
              desktopGlobalVerificationLevel: 'l2',
            ),
      restoreOfficial: (_) async {
        await gate.future;
        restored = true;
        return _snapshot(authorized: true);
      },
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('正常'), findsNWidgets(2));
    expect(find.text('原配置已安全备份，随时可以恢复官方配置'), findsNothing);

    await _chooseService(tester, LocalCodingVendor.codex, 'Codex 官方账号');
    await tester.pumpAndSettle();
    expect(find.textContaining('ReadyAgent 不再自动更新版本，已安装的版本保留'), findsOneWidget);
    expect(find.textContaining('将按切换时的备份恢复 Codex 桌面端 原有配置'), findsOneWidget);
    await tester.tap(find.text('恢复'));
    await tester.pump();
    await tester.pump();

    expect(find.descendant(of: find.byKey(const ValueKey('tool-service-codex')),
        matching: find.text('切换中…')), findsOneWidget);
    expect(find.text('Claude').hitTestable(), findsOneWidget);
    expect(find.text('正在恢复 Codex 官方配置'), findsNothing);
    expect(find.text('查看进度'), findsNothing);
    expect(find.textContaining('正在处理，可点击'), findsNothing);

    final claudeBefore = tester.widget<UiSelect<String>>(
        find.byKey(const ValueKey('tool-service-claude'))).value;
    final inspectionsBeforeRestore = service.inspectCalls;
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('正在恢复 Codex 官方配置'), findsNothing);

    expect(service.restoreCalls, 1);
    expect(service.restoredTargets, [LocalCodingTarget.codexDesktop]);
    expect(find.text('Codex 官方账号'), findsOneWidget);
    expect(service.inspectCalls, inspectionsBeforeRestore);
    expect(find.text('正在检测'), findsNothing);
    expect(find.text('Codex 官方账号'), findsOneWidget);
    expect(tester.widget<UiSelect<String>>(
        find.byKey(const ValueKey('tool-service-claude'))).value, claudeBefore);
    expect(find.textContaining('完全退出 Codex（包括系统托盘）'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('命令行遗留验证失败不影响桌面端恢复后的卡片状态', (tester) async {
    var restored = false;
    final service = _FakeOperations(
      inspect: () async => restored
          ? _snapshot(authorized: true)
          : _snapshot(
              authorized: true,
              currentService: LocalCodingCurrentService.readyagent,
              globalVerificationLevel: 'l3',
              desktopGlobalVerificationLevel: 'l2',
              supportedMethods: const {'verify.execute'},
            ),
      restoreOfficial: (_) async {
        restored = true;
        return _snapshot(authorized: true);
      },
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollHandler = () => service.verifiedTargets.length <= 1
        ? _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.failed,
            stage: 'l3',
            errorCode: 'LCT-CODEX_CLI-GATEWAY-UNREACHABLE',
          )
        : _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded,
            stage: 'l2',
          );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(service.verifiedTargets, [LocalCodingTarget.codexDesktop, LocalCodingTarget.codexCli]);
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(find.textContaining('请检查 API 地址、网络和代理设置'), findsWidgets);

    await _chooseService(tester, LocalCodingVendor.codex, 'Codex 官方账号');
    final claudeBefore = tester.widget<UiSelect<String>>(
        find.byKey(const ValueKey('tool-service-claude'))).value;
    final inspectionsBeforeRestore = service.inspectCalls;
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();

    expect(service.restoredTargets, [LocalCodingTarget.codexDesktop]);
    expect(find.text('Codex 官方账号'), findsOneWidget);
    expect(service.inspectCalls, inspectionsBeforeRestore);
    expect(find.text('Codex 官方账号'), findsOneWidget);
    expect(tester.widget<UiSelect<String>>(
        find.byKey(const ValueKey('tool-service-claude'))).value, claudeBefore);
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(service.switchCalls, 0);
  });

  testWidgets('陷阱 §41 · 配置在别处回到官方后,遗留的验证失败记录不再算「需要处理」', (tester) async {
    // 用户在ReadyAgent之外把配置改回官方(或另一形态的恢复把共用配置带回官方):
    // 没有任何恢复批处理来清这条失败记录,状态判定必须自己看配置还指不指向ReadyAgent。
    var official = false;
    final service = _FakeOperations(
      inspect: () async => official
          ? _snapshot(authorized: true)
          : _snapshot(
              authorized: true,
              currentService: LocalCodingCurrentService.readyagent,
              globalVerificationLevel: 'l3',
              desktopGlobalVerificationLevel: 'l2',
              supportedMethods: const {'verify.execute'},
            ),
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollHandler = () => service.verifiedTargets.length <= 1
        ? _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.failed,
            stage: 'l3',
            errorCode: 'LCT-CODEX_CLI-GATEWAY-UNREACHABLE',
          )
        : _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded,
            stage: 'l2',
          );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(find.text('需要处理'), findsNothing);

    official = true;
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();

    expect(service.restoreCalls, 0);
    expect(find.text('Codex 官方账号'), findsOneWidget);
    // Codex 的单项检测不能顺带采纳另一张卡片的外部改动。
    expect(find.text('Claude 官方账号'), findsNothing);
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).at(1));
    await tester.pumpAndSettle();
    expect(find.text('Claude 官方账号'), findsOneWidget);
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
  });

  testWidgets('Claude 恢复官方账号时同时恢复受管命令行和桌面端', (tester) async {
    var restored = false;
    final service = _FakeOperations(
      inspect: () async => restored
          ? _snapshot(authorized: true)
          : _snapshot(
              authorized: true,
              currentService: LocalCodingCurrentService.readyagent,
              globalVerificationLevel: 'l3',
              desktopGlobalVerificationLevel: 'l2',
              supportedMethods: const {'verify.execute'},
            ),
      restoreOfficial: (_) async {
        restored = true;
        return _snapshot(authorized: true);
      },
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollHandler = () => service.verifiedTargets.length <= 1
        ? _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.failed,
            stage: 'l3',
            errorCode: 'LCT-CLAUDE_CLI-GATEWAY-UNREACHABLE',
          )
        : _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded,
            stage: 'l2',
          );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    // 第二张卡是 Claude。
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).last);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(service.verifiedTargets, [LocalCodingTarget.claudeDesktop, LocalCodingTarget.claudeCli]);
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(find.textContaining('请检查 API 地址、网络和代理设置'), findsWidgets);

    await _chooseService(tester, LocalCodingVendor.claude, 'Claude 官方账号');
    await tester.pumpAndSettle();
    expect(find.textContaining('将按切换时的备份恢复 Claude Code、Claude 桌面端 原有配置'), findsOneWidget);
    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();

    expect(service.restoredTargets, [LocalCodingTarget.claudeCli, LocalCodingTarget.claudeDesktop]);
    expect(find.text('Claude 官方账号'), findsOneWidget);
    expect(service.inspectCalls, 1);
    expect(service.inspectedVendors, contains(LocalCodingVendor.claude));
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(service.switchCalls, 0);
  });

  for (final vendor in LocalCodingVendor.profileVendors) {
    for (final initial in [LocalCodingToolUiState.notInstalled, LocalCodingToolUiState.repairable]) {
      testWidgets('${vendor.name} 桌面端无安装记录，检测到 ${initial.name} 直接补装', (tester) async {
        final target = vendor.cliTarget;
        late final _FakeOperations service;
        bool ready() => service.installedTargets.contains(target);
        service = _FakeOperations(inspect: () async => _snapshot(
          authorized: false,
          targetStates: {target: ready() ? LocalCodingToolUiState.installedUnmanaged : initial},
          supportedMethods: const {'requirements.get', 'install.execute', 'operation.get'},
        ));
        service.startInstallResponse = _operation(target: target, kind: LocalCodingOperationKind.install,
            state: LocalCodingOperationState.running, stage: 'downloading');
        service.pollResponse = _operation(target: target, kind: LocalCodingOperationKind.install,
            state: LocalCodingOperationState.succeeded, stage: 'detecting');
        await _pumpPage(tester, service,
            installationProbe: (v) async => v != vendor || ready(),
            engineProbe: (v) async => v != vendor || ready());
        await tester.pump();
        await tester.pump();
        expect(find.textContaining('正在恢复 ${vendor.displayName}'), findsOneWidget);
        expect(find.text('安装独立命令行'), findsNothing);
        expect(find.text('修复命令行'), findsNothing);
        expect(service.installedTargets, [target]);
        expect(service.installModes, [initial == LocalCodingToolUiState.repairable
            ? LocalCodingInstallMode.repair : LocalCodingInstallMode.install]);
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(find.text('打开桌面端'), findsNWidgets(2));
        expect(find.textContaining('正在恢复'), findsNothing);
        expect(service.installedTargets, [target]);
      });
    }
  }

  testWidgets('Codex 安装修复只重装程序，即使服务商可用也不写配置', (tester) async {
    const target = LocalCodingTarget.codexDesktop;
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: true,
      targetStates: const {target: LocalCodingToolUiState.repairable},
      supportedMethods: const {'install.execute', 'operation.get', 'requirements.get'},
    ));
    service.startInstallResponse = _operation(target: target,
        kind: LocalCodingOperationKind.install, state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollResponse = _operation(target: target,
        kind: LocalCodingOperationKind.install, state: LocalCodingOperationState.succeeded, stage: 'detecting');
    await _pumpPage(tester, service, engineProbe: (_) async => true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('修复安装'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(service.installedTargets, contains(target));
    expect(service.installModes, contains(LocalCodingInstallMode.repair));
    expect(service.switchedTargets, isEmpty);
    expect(service.enableCalls, 0);
  });

  for (final vendor in LocalCodingVendor.values) {
    testWidgets('${vendor.name}: 已有命令行时只装桌面端且不改模型配置', (tester) async {
      var installed = false;
      final target = vendor.desktopTarget;
      final withWorkBuddy = vendor == LocalCodingVendor.workBuddy;
      final count = withWorkBuddy ? 3 : 2;
      final service = _FakeOperations(
          inspect: () async => _snapshot(
                authorized: false,
                registrationAvailable: false,
                desktopUiState: installed
                    ? LocalCodingToolUiState.installedUnmanaged
                    : LocalCodingToolUiState.notInstalled,
                workBuddy: withWorkBuddy ? WorkBuddyStatus.fromJson({
                  'installation': installed ? 'installed_unmanaged' : 'not_installed',
                  'version': installed ? '5.11.3' : '',
                  'can_install': true,
                  if (installed) 'connection': 'ok',
                }) : null,
                supportedMethods: {
                  if (withWorkBuddy) 'workbuddy.models',
                  'install.execute',
                  'operation.get',
                  'requirements.get'
                },
              ));
      service.startInstallResponse = _operation(
          target: target,
          kind: LocalCodingOperationKind.install,
          state: LocalCodingOperationState.running,
          stage: 'downloading');
      service.pollResponse = _operation(
          target: target,
          kind: LocalCodingOperationKind.install,
          state: LocalCodingOperationState.succeeded,
          stage: 'detecting');
      await _pumpPage(tester, service);
      await tester.pumpAndSettle();
      expect(find.text('未安装'), findsNWidgets(count));
      expect(find.text('查看系统要求'), findsNothing);
      final label = tester.widget<Text>(find.text('未安装').first);
      expect(label.style?.color, const Color(0xFFB7790A));
      await tester.tap(find.text('安装桌面端').at(vendor.index));
      await tester.pump();
      await tester.pump();
      expect(service.requirementTargets, [target]);
      expect(service.installedTargets, [target]);
      expect(service.switchedTargets, isEmpty);
      expect(
          find.text('正在安装 ${localCodingVendorName(vendor)}'), findsOneWidget);
      if (withWorkBuddy) {
        final succeeded = service.pollResponse;
        service.pollResponse = _operation(target: target, kind: LocalCodingOperationKind.install,
            state: LocalCodingOperationState.failed, stage: 'downloading',
            errorCode: 'LCT-WORKBUDDY_DESKTOP-INSTALL-DOWNLOAD_FAILED');
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(find.text('诊断详情'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('batch-progress-close')));
        await tester.pumpAndSettle();
        service.pollResponse = succeeded;
        await tester.tap(find.text('安装桌面端').at(vendor.index));
        await tester.pump();
        await tester.pump();
        expect(service.installedTargets, [target, target]);
      }
      installed = true;
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(service.switchedTargets, isEmpty);
      expect(service.registerCalls, 0);
      expect(service.verifiedTargets, isEmpty);
      expect(find.text('打开桌面端'), findsOneWidget);
      expect(find.text('安装桌面端'), findsNWidgets(count - 1));
      expect(find.text('未安装'), findsNWidgets(count - 1));
    });
  }

  testWidgets('点安装时重新检查，同时补装此前页面显示已存在的 Claude CLI', (tester) async {
    var cliMissing = false;
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false, registrationAvailable: false,
      desktopUiState: LocalCodingToolUiState.notInstalled,
      toolUiState: cliMissing ? LocalCodingToolUiState.notInstalled
          : LocalCodingToolUiState.installedUnmanaged,
      supportedMethods: const {'requirements.get', 'install.execute', 'operation.get'},
    ));
    service.startInstallResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.succeeded, stage: 'detecting');
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    cliMissing = true;
    await tester.tap(find.text('安装桌面端').last);
    await tester.pump();
    await tester.pump();
    expect(service.requirementTargets, [LocalCodingTarget.claudeDesktop]);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(service.requirementTargets, [LocalCodingTarget.claudeDesktop, LocalCodingTarget.claudeCli]);
    expect(service.installedTargets, [LocalCodingTarget.claudeDesktop, LocalCodingTarget.claudeCli]);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  });

  for (final vendor in LocalCodingVendor.profileVendors) {
    testWidgets('${vendor.displayName} 桌面端和独立命令行一起安装并验证', (tester) async {
      final service = _FakeOperations(inspect: () async => _snapshot(
        authorized: false, registrationAvailable: false,
        desktopUiState: LocalCodingToolUiState.notInstalled,
        toolUiState: LocalCodingToolUiState.notInstalled,
        supportedMethods: const {'requirements.get', 'install.execute', 'operation.get'},
      ));
      service.startInstallResponse = _operation(kind: LocalCodingOperationKind.install,
          state: LocalCodingOperationState.running, stage: 'downloading');
      service.pollResponse = _operation(kind: LocalCodingOperationKind.install,
          state: LocalCodingOperationState.succeeded, stage: 'detecting');
      await _pumpPage(tester, service, engineProbe: (_) async =>
          service.installedTargets.contains(vendor.cliTarget));
      await tester.pumpAndSettle();
      await tester.tap(find.text('安装桌面端').at(vendor.index));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(service.installedTargets, [vendor.desktopTarget, vendor.cliTarget]);
      expect(service.requirementTargets, [vendor.desktopTarget, vendor.cliTarget]);
    });
  }

  testWidgets('停留在工具页期间删除 CLI，点击服务连接刷新自动补装', (tester) async {
    var removed = false;
    late final _FakeOperations service;
    bool missing() => removed && service.installedTargets.isEmpty;
    service = _FakeOperations(inspect: () async => _snapshot(
      authorized: false,
      targetStates: {LocalCodingTarget.codexCli: missing()
          ? LocalCodingToolUiState.notInstalled : LocalCodingToolUiState.installedUnmanaged},
      supportedMethods: const {'requirements.get', 'install.execute', 'operation.get'},
    ));
    service.startInstallResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollResponse = _operation(kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.succeeded, stage: 'detecting');
    await _pumpPage(tester, service, installationProbe: (_) async => !missing(),
        engineProbe: (_) async => !missing());
    await tester.pumpAndSettle();
    expect(service.installedTargets, isEmpty);
    removed = true;
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    await tester.pump();
    await tester.pump();
    expect(service.installedTargets, [LocalCodingTarget.codexCli]);
    expect(find.textContaining('正在恢复 Codex'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.textContaining('正在恢复 Codex'), findsNothing);
  });

  testWidgets('服务连接刷新同时验证所选厂商的桌面端和 CLI', (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: true, currentService: LocalCodingCurrentService.readyagent,
      supportedMethods: const {'verify.execute'},
    ));
    service.startVerifyResponse = _operation(kind: LocalCodingOperationKind.verify,
        state: LocalCodingOperationState.running, stage: 'l1');
    service.pollResponse = _operation(kind: LocalCodingOperationKind.verify,
        state: LocalCodingOperationState.succeeded, stage: 'l3');
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('检测命令行'), findsNothing);
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).at(1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(service.verifiedTargets, containsAll([LocalCodingTarget.claudeCli, LocalCodingTarget.claudeDesktop]));
    expect(service.lastVerifyScope, LocalCodingVerifyScope.global);
  });

  testWidgets('F31 v3.11 · 接入进度弹框可关闭:后台继续,卡片「查看进度」可重开,完成后横幅', (tester) async {
    var installed = false;
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: false,
        // 环境未开放:接入链只做第①步(安装),装完即停,好只盯弹框的开合。
        registrationAvailable: false,
        toolUiState: installed
            ? LocalCodingToolUiState.installedUnmanaged
            : LocalCodingToolUiState.notInstalled,
        desktopUiState: installed
            ? LocalCodingToolUiState.installedUnmanaged
            : LocalCodingToolUiState.notInstalled,
        supportedMethods: const {
          'requirements.get',
          'install.plan',
          'install.execute',
          'operation.get',
          'operation.cancel',
          'verify.execute',
        },
      ),
    );
    service.startInstallResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.running,
      stage: 'downloading',
      progressKind: LocalCodingProgressKind.determinate,
      progressValue: 40,
      cancellable: true,
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.succeeded,
      stage: 'detecting',
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, '安装桌面端').first);

    await tester.pump();
    await tester.pump();
    expect(find.text('正在安装 Codex'), findsOneWidget);
    expect(find.text('关闭此窗口不会中断安装，可随时在卡片上点「查看进度」'), findsOneWidget);

    // 右上角 × 关闭:弹框消失,安装没被取消,卡片进入进行中并给「查看进度」。
    await tester.tap(find.byKey(const ValueKey('batch-progress-close')));
    await tester.pump();
    await tester.pump();
    expect(find.text('正在安装 Codex'), findsNothing);
    expect(service.cancelledOperations, isEmpty);
    expect(find.text('查看进度'), findsOneWidget);

    // 「查看进度」重新打开同一弹框,Esc 也能关。
    await tester.tap(find.text('查看进度'));
    await tester.pump();
    await tester.pump();
    expect(find.text('正在安装 Codex'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump();
    expect(find.text('正在安装 Codex'), findsNothing);

    // 桌面端安装完成后重新读取快照。
    installed = true;
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(service.installedTargets, [LocalCodingTarget.codexDesktop]);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('正在安装 Codex'), findsNothing);
    expect(find.text('安装完成，Codex 已可以使用'), findsOneWidget);
    expect(find.text('查看进度'), findsNothing);
    expect(find.text('已安装'), findsOneWidget);
    expect(find.text('未安装'), findsOneWidget);
  });

  testWidgets('契约 §2.7.2 · global_drifted 卡显示需要处理并提供修复配置;2026-09-18 起也能恢复官方配置',
      (tester) async {
    var restored = false;
    final service = _FakeOperations(
      inspect: () async => restored
          ? _snapshot(authorized: true)
          : _snapshot(
              authorized: true,
              currentService: LocalCodingCurrentService.readyagent,
              globalDrifted: true,
              supportedMethods: const {
                'diagnostics.get_latest',
                'verify.execute'
              },
            ),
      restoreOfficial: (_) async {
        restored = true;
        return _snapshot(authorized: true);
      },
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('需要处理'), findsNothing);
    expect(find.byTooltip(RegExp(r'^配置已改动(?:\n|$)')), findsNWidgets(2));
    expect(find.textContaining('自定义模型 API 配置被修改，点「修复配置」重写 ReadyAgent 线路'),
        findsNWidgets(2));
    expect(find.text('修复配置'), findsNWidgets(2));
    expect(find.text('运行正常'), findsNothing);

    // 两个形态都需要处理时也留着退回官方的路(此前没有任何形态状态正常就没有入口)。
    expect(find.text('恢复官方配置'), findsNothing);
    await _chooseService(tester, LocalCodingVendor.codex, 'Codex 官方账号');
    await tester.pumpAndSettle();
    expect(find.textContaining('将按切换时的备份恢复 Codex 桌面端 原有配置'), findsOneWidget);
    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();
    expect(service.restoredTargets, [LocalCodingTarget.codexDesktop]);
    expect(find.text('Codex 官方账号'), findsOneWidget);
    expect(service.inspectCalls, 1); // 无额外全量检查。
  });

  testWidgets('社区 BYOK 不依赖 ReadyAgent 设备授权，已验证配置继续可用', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: false,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3',
        desktopGlobalVerificationLevel: 'l2',
        supportedMethods: const {'diagnostics.get_latest', 'verify.execute'},
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('正常'), findsNWidgets(2));
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('授权已失效'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(find.byType(UiSelect<String>), findsNWidgets(2));
    expect(service.registerCalls, 0);
    expect(service.switchCalls, 0);
  });

  testWidgets('契约 §2.7 B3 · ReadyAgent 配置缺少本机切换记录:需要处理,说明原因,修复配置走重新切换', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalDrifted: true,
        globalSwitched: false,
        supportedMethods: const {'diagnostics.get_latest', 'verify.execute'},
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('需要处理'), findsNothing);
    expect(find.byTooltip(RegExp(r'^缺少切换记录(?:\n|$)')), findsNWidgets(2));
    expect(find.byTooltip(RegExp(r'^配置已改动(?:\n|$)')), findsNothing);
    expect(find.textContaining('缺少本机切换记录（可能重装或清理过 ReadyAgent），点「修复配置」重新接入'),
        findsNWidgets(2));
    expect(find.text('修复配置'), findsNWidgets(2));
  });

  testWidgets('命令行暂不支持不影响桌面卡片', (tester) async {
    final service = _FakeOperations(
        inspect: () async => _snapshot(
              authorized: false,
              toolUiState: LocalCodingToolUiState.unsupported,
            ));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('已安装'), findsNWidgets(2));
    expect(find.text('打开桌面端'), findsNWidgets(2));
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('安装独立命令行'), findsNothing);
    expect(find.text('升级到 0.154.0'), findsNothing);
    expect(service.installedTargets, isEmpty);
  });

  testWidgets('v1.7 §7.3 · policy_conflict 解释企业 managed-settings,卡级切换只作用桌面端',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        policyConflictTarget: LocalCodingTarget.claudeDesktop,
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('暂不支持'), findsOneWidget);
    expect(find.text('查看原因'), findsOneWidget);
    await tester.ensureVisible(find.text('查看原因'));
    await tester.tap(find.text('查看原因'));
    await tester.pumpAndSettle();
    expect(find.textContaining('企业'), findsOneWidget);
    expect(find.textContaining('managed-settings'), findsOneWidget);
    expect(
        find.text('错误码：LCT-CLAUDE_CLI-CONFIG-POLICY_CONFLICT'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    expect(find.text('重新配置'), findsNothing);
    expect(service.switchedTargets, isEmpty);
  });

  testWidgets('桌面端暂不支持时不受命令行已切换状态影响', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        desktopCurrentService: LocalCodingCurrentService.official,
        desktopUiState: LocalCodingToolUiState.unsupported,
        desktopErrorCode: 'LCT-CODEX_DESKTOP-DETECT-UNTRUSTED_PATH',
        supportedMethods: const {'verify.execute'},
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('已切换为自定义模型 API，尚未检测服务连接'), findsNothing);
    expect(find.widgetWithText(FilledButton, '重新检测'), findsNothing);
    expect(find.text('查看原因'), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, '查看原因'), findsNothing);
  });

  testWidgets('2026-09-17 · 进页面只检测:已装未接入的形态不自动切换,底部只保留打开桌面端', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
          authorized: true, supportedMethods: const {'verify.execute'}),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();

    expect(service.switchCalls, 0);
    expect(find.text('Codex 官方账号'), findsOneWidget);
    expect(find.text('Claude 官方账号'), findsOneWidget);
    expect(find.text('重新配置'), findsNothing);
    expect(find.text('打开桌面端'), findsNWidgets(2));
    expect(find.text('开始接入'), findsNothing);
    expect(find.text('正在接入 Codex'), findsNothing);
    expect(find.text('版本管理'), findsNothing);
  });

  for (final vendor in LocalCodingVendor.profileVendors) {
    testWidgets('${vendor.name} 进页和前台恢复只展示配置，不自动补验或伪造 L3', (tester) async {
      final service = _FakeOperations(inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        desktopGlobalVerificationLevel: vendor == LocalCodingVendor.codex ? 'l2' : 'l1',
        globalVerificationLevel: 'l1',
        supportedMethods: const {'verify.execute'},
      ));
      await _pumpPage(tester, service);
      await tester.pumpAndSettle();
      expect(find.text('CLI 已配置'), findsWidgets);
      expect(find.text('已配置'), findsWidgets);
      expect(find.text('CLI 服务正常'), findsNothing);
      expect(find.byTooltip(RegExp('^深度检测.*消耗额度')), findsWidgets);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(service.verifiedTargets, isEmpty);
    });
  }

  testWidgets('手动只校验桌面端时，不能提示模型调用已验证', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        desktopGlobalVerificationLevel: 'l1',
        supportedMethods: const {'verify.execute'},
      ),
    );
    service.startVerifyResponse = _operation(
        kind: LocalCodingOperationKind.verify, state: LocalCodingOperationState.running, stage: 'l1');
    service.pollResponse = _operation(
        kind: LocalCodingOperationKind.verify, state: LocalCodingOperationState.succeeded, stage: 'l2');
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(LocalCodingToolsPage)));
    final run = container.read(localCodingToolsProvider.notifier)
        .recheckVendor(LocalCodingVendor.codex, formFactor: LocalCodingFormFactor.desktop);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await run;
    await tester.pumpAndSettle();
    expect(service.verifiedTargets, [LocalCodingTarget.codexDesktop]);
    expect(find.text('Codex 桌面端配置已校验，未调用模型'), findsOneWidget);
    expect(find.text('Codex 服务连接正常'), findsNothing);
  });

  testWidgets('2026-09-15 · 已切换卡片重新检测:不弹进度弹框,验证服务连接显示在卡片里,结果用浮动通知',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3',
        desktopGlobalVerificationLevel: 'l2',
        supportedMethods: const {'verify.execute'},
      ),
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.succeeded,
      stage: 'l3',
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    await tester.pump();
    await tester.pump();
    await tester.pump();

    // 桌面端验证沿用整页进度，工具行保持原高。
    expect(find.text('正在检测 Codex'), findsNothing);
    expect(find.textContaining('Codex 校验桌面端配置'), findsOneWidget);
    expect(find.text('正在检测'), findsOneWidget);

    for (var i = 0; i < 2; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(service.verifiedTargets, [LocalCodingTarget.codexDesktop, LocalCodingTarget.codexCli]);
    expect(service.lastVerifyScope, LocalCodingVerifyScope.global);
    expect(find.text('正在检测'), findsNothing);
    // 检测的是整台机器:标题"检测完成",第二行才是这张卡的连接结果。
    expect(find.text('检测完成'), findsOneWidget);
    expect(find.text('Codex 服务连接正常'), findsOneWidget);
  });

  for (final verified in [false, true]) {
    testWidgets('代理配置未覆盖不覆盖真实验证状态: verified=$verified', (tester) async {
      final service = _FakeOperations(
        inspect: () async => _snapshot(
          authorized: true,
          currentService: LocalCodingCurrentService.readyagent,
          globalVerificationLevel: verified ? 'l3' : '',
          desktopGlobalVerificationLevel: verified ? 'l2' : '',
          proxyStatus: _uncoveredProxy(),
        ),
      );
      await _pumpPage(tester, service);
      await tester.pumpAndSettle();
      expect(find.text('需要处理'), findsNothing);
      expect(find.text('被系统代理拦截'), findsNothing);
      expect(find.textContaining('可能受'), findsNothing);
      expect(find.text('修复配置'), findsNothing);
      if (verified) {
        expect(find.text('正常'), findsNWidgets(2));
      } else {
        expect(find.text('运行正常'), findsNothing);
        expect(find.text('已配置'), findsWidgets);
      }
      expect(service.proxyFixCalls, 0);
    });
  }

  testWidgets('首次接入保留代理设置,不预先设直连例外', (tester) async {
    var switched = false;
    LocalCodingToolsSnapshot snapshot() => _snapshot(
          authorized: true,
          currentService: switched
              ? LocalCodingCurrentService.readyagent
              : LocalCodingCurrentService.official,
          proxyStatus: _uncoveredProxy(),
        );
    final service = _FakeOperations(
      inspect: () async => snapshot(),
      switchToReadyAgent: (_) async {
        switched = true;
        return snapshot();
      },
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await _configureFromMenu(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('会被它拦截'), findsNothing);
    expect(find.textContaining('代理例外'), findsNothing);
    await tester.pumpAndSettle();
    expect(service.switchCalls, greaterThan(0));
    expect(service.proxyFixCalls, 0);
  });

  testWidgets('检测期间 Claude 宿主丢失，只补装一次并重新验证桌面端', (tester) async {
    late final _FakeOperations service;
    const desktop = LocalCodingTarget.claudeDesktop;
    var missing = false;
    service = _FakeOperations(inspect: () async => _snapshot(
      authorized: true,
      currentService: LocalCodingCurrentService.readyagent,
      desktopGlobalVerificationLevel: 'l2',
      globalVerificationLevel: 'l3',
      claudeHost: missing ? LocalCodingComponentState.missing : LocalCodingComponentState.present,
      supportedMethods: const {'verify.execute', 'install.execute', 'operation.get'},
    ));
    service.startVerifyResponse = _operation(target: desktop, kind: LocalCodingOperationKind.verify,
        state: LocalCodingOperationState.running, stage: 'l1');
    service.startInstallResponse = _operation(target: desktop, kind: LocalCodingOperationKind.install,
        state: LocalCodingOperationState.running, stage: 'downloading');
    service.pollHandler = () {
      if (service.installedComponents.isEmpty) {
        missing = true;
        return _operation(target: desktop, kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.failed, stage: 'l1',
            errorCode: 'LCT-CLAUDE_DESKTOP-VERIFY-COMPONENT_MISSING');
      }
      if (missing) {
        missing = false;
        return _operation(target: desktop, kind: LocalCodingOperationKind.install,
            state: LocalCodingOperationState.succeeded, stage: 'detecting');
      }
      return _operation(target: service.verifiedTargets.last, kind: LocalCodingOperationKind.verify,
          state: LocalCodingOperationState.succeeded, stage: 'l2');
    };
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).last);
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(service.installedComponents, ['claude_desktop:claude_code_host']);
    expect(service.verifiedTargets, [desktop, desktop, LocalCodingTarget.claudeCli]);
    expect(service.switchedTargets, isEmpty);
    expect(find.text('修复配置'), findsNothing);
  });

  testWidgets('桌面端正常但 CLI 密钥验证失败时，卡片展示原因且不引导重写配置', (tester) async {
    final service = _FakeOperations(inspect: () async => _snapshot(
      authorized: true,
      currentService: LocalCodingCurrentService.readyagent,
      globalVerificationLevel: 'l3',
      desktopGlobalVerificationLevel: 'l2',
      supportedMethods: const {'verify.execute'},
    ));
    service.startVerifyResponse = _operation(kind: LocalCodingOperationKind.verify,
        state: LocalCodingOperationState.running, stage: 'l1');
    service.pollHandler = () => service.verifiedTargets.last.isDesktop
        ? _operation(kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded, stage: 'l2')
        : _operation(kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.failed, stage: 'l3',
            errorCode: 'LCT-CODEX_CLI-AUTH-TOKEN_EXPIRED',
            errorDetail: 'HTTP 401 · private text');
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(find.byTooltip(RegExp(r'^API Key 验证失败[\s\S]*HTTP 401')), findsOneWidget);
    expect(find.textContaining('private text'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(service.switchedTargets, isEmpty);
  });

  for (final failure in ['PROXY_INTERFERENCE', 'QUOTA_EXHAUSTED']) {
    testWidgets('真实请求失败才诊断,代理线索不覆盖其它错误:$failure', (tester) async {
      final service = _FakeOperations(
        inspect: () async => _snapshot(
          authorized: true,
          currentService: LocalCodingCurrentService.readyagent,
          globalVerificationLevel: 'l3',
          desktopGlobalVerificationLevel: 'l2',
          proxyStatus: _uncoveredProxy(),
          supportedMethods: const {'verify.execute'},
        ),
      );
      service.startVerifyResponse = _operation(
        kind: LocalCodingOperationKind.verify,
        state: LocalCodingOperationState.running,
        stage: 'l1',
      );
      var fail = true;
      service.pollHandler = () => fail && service.verifiedTargets.length == 1
          ? _operation(
              kind: LocalCodingOperationKind.verify,
              state: LocalCodingOperationState.failed,
              stage: 'l3',
              errorCode: 'LCT-CODEX_CLI-GATEWAY-$failure',
              errorDetail: failure == 'QUOTA_EXHAUSTED'
                  ? 'HTTP 429 · quota exceeded'
                  : '连接超时')
          : _operation(
              kind: LocalCodingOperationKind.verify,
              state: LocalCodingOperationState.succeeded,
              stage: 'l2');
      await _pumpPage(tester, service);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 600));
      }
      await tester.pumpAndSettle();
      if (failure == 'PROXY_INTERFERENCE') {
        expect(find.byTooltip(RegExp(r'^连接失败，可能受代理影响(?:\n|$)')), findsOneWidget);
        expect(find.text('修复配置'), findsOneWidget);
      } else {
        expect(find.byTooltip(RegExp(r'^中转站拒绝请求(?:\n|$)')), findsOneWidget);
        expect(find.textContaining('可能受'), findsNothing);
      }
      expect(service.proxyFixCalls, 0);
      fail = false;
      await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 600));
      }
      await tester.pumpAndSettle();
      expect(find.byTooltip(RegExp(r'^连接失败，可能受代理影响(?:\n|$)')), findsNothing);
      expect(find.text('需要处理'), findsNothing);
      expect(service.proxyFixCalls, 0);
    });
  }

  testWidgets('2026-09-18 · 被代理软件转走:卡片说清原因,不引导修复配置,主按钮是重新检测', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3',
        desktopGlobalVerificationLevel: 'l2',
        supportedMethods: const {'verify.execute'},
      ),
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollHandler = () => service.verifiedTargets.length <= 1
        ? _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.failed,
            stage: 'l3',
            errorCode: 'LCT-CODEX_CLI-GATEWAY-PROXY_DIVERTED',
            errorDetail: '探测超时（90 秒内没有任何回答）',
          )
        : _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded,
            stage: 'l2',
          );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();

    expect(find.byTooltip(RegExp(r'^连接失败，可能受代理影响(?:\n|$)')), findsWidgets);
    expect(find.textContaining('把 api.beeaicloud.com 设为直连'), findsWidgets);
    expect(find.textContaining('直连规则见「诊断详情」'), findsWidgets);
    expect(find.text('无法连接'), findsNothing);
    // ReadyAgent修不了用户的代理软件:不给「修复配置」,主按钮是重新检测。
    expect(find.text('修复配置'), findsNothing);
    expect(find.widgetWithText(FilledButton, '重新检测'), findsOneWidget);
  });

  for (final code in ['LCT-CODEX_CLI-AUTH-INSUFFICIENT_CREDIT', 'LCT-CODEX_CLI-GATEWAY-INSUFFICIENT_BALANCE']) {
  testWidgets('$code 余额不足保留安装和打开入口，充值后重新检测消除橙色提示', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3',
        desktopGlobalVerificationLevel: 'l2',
        supportedMethods: const {'verify.execute'},
      ),
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollHandler = () => service.verifiedTargets.length <= 1
        ? _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.failed,
            stage: 'l2',
            errorCode: code,
          )
        : _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded,
            stage: 'l2',
          );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();

    final warning = find.text('余额不足，请充值后使用');
    expect(warning, findsOneWidget);
    expect(tester.widget<Text>(warning).style?.color, Colors.orange.shade900);
    expect(find.text('已安装'), findsWidgets);
    expect(find.text('打开桌面端'), findsWidgets);
    expect(find.text('修复配置'), findsNothing);
    expect(find.text('授权已失效'), findsNothing);
    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();
    expect(warning, findsNothing);
    expect(service.verifiedTargets.every((t) => t.vendor == LocalCodingVendor.codex), isTrue);
  });
  }

  testWidgets('2026-09-20 · 备用模型通过:卡片显示已配置,提示当前配置的模型线路不可用、可换模型',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3',
        desktopGlobalVerificationLevel: 'l2',
        supportedMethods: const {'verify.execute'},
      ),
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollHandler = () => service.verifiedTargets.length <= 1
        ? _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded,
            stage: 'l3',
            result: const {
              'verification_level': 'l3',
              'verified_at': '2026-09-20T10:00:00Z',
              'model_warning': {
                'error_code': 'LCT-CODEX_CLI-GATEWAY-UPSTREAM_UNAVAILABLE',
                'error_detail': 'HTTP 502 · Upstream request failed',
                'working_model': 'gpt-5.6-terra',
              },
            },
          )
        : _operation(
            kind: LocalCodingOperationKind.verify,
            state: LocalCodingOperationState.succeeded,
            stage: 'l2',
          );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();

    // 服务是通的:不判失败、不给修复配置;但要说清换个模型就能用。
    expect(find.text('正常'), findsWidgets);
    expect(find.text('修复配置'), findsNothing);
    expect(find.text('无法连接'), findsNothing);
    expect(find.textContaining('当前配置的模型线路暂时不可用（HTTP 502）'), findsWidgets);
    expect(find.textContaining('gpt-5.6-terra'), findsWidgets);
  });

  testWidgets('2026-09-15 · 中转站 503:卡片说清是中转站的问题,不引导修复配置,诊断详情给中转站原话',
      (tester) async {
    const detail =
        'HTTP 503 · auth_unavailable: no auth available (providers=codex, model=gpt-5.6-luna)';
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3',
        desktopGlobalVerificationLevel: 'l2',
        supportedMethods: const {'verify.execute', 'diagnostics.get_latest'},
      ),
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.failed,
      stage: 'l3',
      errorCode: 'LCT-CODEX_CLI-GATEWAY-UPSTREAM_UNAVAILABLE',
      errorDetail: detail,
    );
    service.diagnosticsResponse = LocalCodingDiagnostics(
      target: LocalCodingTarget.codexCli,
      bridgeVersion: '0.5.0',
      kind: 'verify',
      stage: 'l3',
      errorCode: 'LCT-CODEX_CLI-GATEWAY-UPSTREAM_UNAVAILABLE',
      errorDetail: detail,
      occurredAt: '2026-09-15T12:00:00Z',
      suggestions: const ['ReadyAgent 中转站暂时不可用，不是本机问题，稍后点「重新检测」'],
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip(RegExp('^(重新检测|深度检测)')).first);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
    await tester.pumpAndSettle();

    expect(find.text('Codex：你配置的模型服务暂时不可用（HTTP 503），不是本机问题，稍后再检测'),
        findsOneWidget);
    expect(find.byTooltip(RegExp(r'^中转站暂时不可用(?:\n|$)')), findsWidgets);
    expect(find.textContaining('中转站原话见「诊断详情」'), findsWidgets);
    expect(find.text('无法连接'), findsNothing);
    // 修复配置修不好中转站:主按钮是重新检测。
    expect(find.text('修复配置'), findsNothing);
    expect(find.widgetWithText(FilledButton, '重新检测'), findsOneWidget);

    await tester.tap(find.byTooltip(RegExp(r'^中转站暂时不可用')).first);
    await tester.pumpAndSettle();
    expect(find.text('中转站返回'), findsOneWidget);
    expect(find.text(detail), findsOneWidget);
  });

  testWidgets('服务连接状态不再显示历史检测时间', (tester) async {
    final verifiedAt = DateTime.now()
        .toUtc()
        .subtract(const Duration(hours: 2, minutes: 5))
        .toIso8601String();
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        currentService: LocalCodingCurrentService.readyagent,
        globalVerificationLevel: 'l3',
        desktopGlobalVerificationLevel: 'l2',
        globalLastVerifiedAt: verifiedAt,
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    // 刚检测完本机状态,但连接是 2 小时前验证的:不显示"刚刚检测"。
    expect(find.text('2 小时前检测'), findsNothing);
    expect(find.text('正常'), findsNWidgets(2));
    expect(find.textContaining('刚刚检测'), findsNothing);
  });

  testWidgets('2026-09-15 · 走官方服务的卡片不显示检测时间', (tester) async {
    final service =
        _FakeOperations(inspect: () async => _snapshot(authorized: true));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('Codex 官方账号'), findsOneWidget);
    expect(find.text('Claude 官方账号'), findsOneWidget);
    expect(find.textContaining('前检测'), findsNothing);
    expect(find.textContaining('刚刚检测'), findsNothing);
  });

  testWidgets('2026-09-15 · Codex 命令行低于最低版本且没有接管路径:Codex 卡不给接入,说明怎么升级,仍可打开',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(authorized: true, codexCliTooOld: true),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    // Codex 卡:命令行过旧、目录也接管不了,共用配置的桌面端也接不了;Claude 卡照常可接入。
    expect(find.text('重新配置'), findsNothing);
    expect(find.textContaining('命令行版本过旧'), findsOneWidget);
    expect(service.installedTargets, isEmpty);
    expect(find.text('打开桌面端'), findsNWidgets(2));
  });

  testWidgets('2026-09-15 · Claude 桌面端太老不支持第三方模型配置且目录没给新版:说明需更新,不提供命令行接入',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        claudeDesktopErrorCode:
            'LCT-CLAUDE_DESKTOP-DETECT-THIRD_PARTY_UNSUPPORTED',
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.textContaining('版本（1.46388.4）过旧，还不支持第三方模型配置'), findsOneWidget);
    expect(find.text('重新配置'), findsNothing);
    expect(service.switchedTargets, isEmpty);
  });

  testWidgets('契约 §2.7.3 · 桌面端 supports_enable=false:卡内说明且不提供命令行接入',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        desktopSupportsEnable: false,
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.textContaining('桌面端 暂不支持自定义模型 API'), findsNWidgets(2));
    expect(find.text('打开桌面端'), findsNWidgets(2));
    expect(find.text('已安装'), findsNWidgets(2));

    expect(find.text('重新配置'), findsNothing);
    expect(service.switchedTargets, isEmpty);
  });

  testWidgets('桌面端配置失败:显示错误码,关闭后可重新接入', (tester) async {
    var switched = false;
    final service = _FakeOperations(
      inspect: () async => switched
          ? _snapshot(
              authorized: true,
              currentService: LocalCodingCurrentService.readyagent,
              desktopCurrentService: LocalCodingCurrentService.official,
              globalVerificationLevel: 'l3',
              supportedMethods: const {'verify.execute'},
            )
          : _snapshot(authorized: false),
      switchToReadyAgent: (target) async {
        if (target.isDesktop) {
          throw const LocalCodingToolsException(
              'LCT-CODEX_DESKTOP-CONFIG-WRITE_FAILED', '桌面端切换失败');
        }
        switched = true;
        return _snapshot(
          authorized: true,
          currentService: LocalCodingCurrentService.readyagent,
          desktopCurrentService: LocalCodingCurrentService.official,
          supportedMethods: const {'verify.execute'},
        );
      },
    );
    service.startVerifyResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.running,
      stage: 'l1',
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.verify,
      state: LocalCodingOperationState.succeeded,
      stage: 'l3',
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    await _configureFromMenu(tester);
    await tester.pumpAndSettle();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    // 切换失败直接提示原因，不弹确认或进度框，也不误报成功。
    expect(find.text('Codex 模型服务切换失败'), findsOneWidget);
    expect(find.text('测试服务'), findsOneWidget);
    expect(find.text('WRITE_FAILED'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('下载诊断日志'), findsNothing);
    expect(find.text('正在接入 Codex'), findsNothing);
    expect(find.textContaining('已切换为'), findsNothing);
    expect(find.text('接入完成，Codex 已可以使用自定义模型 API'), findsNothing);
    expect(service.switchedTargets, [LocalCodingTarget.codexDesktop]);
    expect(service.startVerifyCalls, 0);
    expect(find.text('自定义模型 API（部分）'), findsNothing);
    expect(find.text('重新配置'), findsNothing);
    expect(find.text('修复配置'), findsNothing);
    expect(find.text('恢复官方配置'), findsNothing);
    expect(find.text('打开桌面端'), findsNWidgets(2));
  });

  testWidgets('契约 §2.7.4 · 目录有更高版本:点击打开桌面端时确认升级',
      (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        supportedMethods: const {
          'install.plan',
          'install.execute',
          'operation.get',
          'verify.execute',
          'catalog.apply',
        },
        desktopAvailableVersion: '26.999.1',
      ),
    );
    service.startInstallResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.running,
      stage: 'downloading',
      progressKind: LocalCodingProgressKind.determinate,
      progressValue: 30,
      cancellable: true,
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.succeeded,
      stage: 'detecting',
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('新版本 26.999.1'), findsNothing);
    expect(find.text('升级到 26.999.1'), findsNothing);
    await tester.tap(find.text('打开桌面端').first);
    await tester.pumpAndSettle();
    expect(find.text('升级并打开 Codex？'), findsOneWidget);
    expect(find.text('Codex CLI'), findsNothing);
    expect(find.text('26.999.1'),
        findsOneWidget);
    expect(service.openAppCalls, 0);
    await tester.tap(find.text('升级并打开'));
    await tester.pump();
    await tester.pump();
    expect(service.installedTargets, [LocalCodingTarget.codexDesktop]);
    expect(service.installModes, [LocalCodingInstallMode.upgrade]);
    expect(find.text('正在升级 Codex'), findsOneWidget);
    expect(find.text('正在下载新版本...'), findsOneWidget);
    for (final step in ['下载安装包', '验证安装包', '安装新版本', '检测软件状态']) {
      expect(find.text(step), findsOneWidget);
    }
    // 官方服务态不追加验证步。
    expect(find.text('检测服务连接'), findsNothing);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(service.startVerifyCalls, 0);
    expect(find.text('升级完成，Codex 桌面端 26.999.1 已可以使用'), findsOneWidget);
    expect(service.openAppCalls, 1);
  });

  testWidgets('命令行有新版时点击打开才提示，取消不打开或安装', (tester) async {
    final service = _FakeOperations(
        inspect: () async => _snapshot(
              authorized: false,
              availableVersion: '0.154.0',
              supportedMethods: const {'install.execute'},
            ));
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    expect(find.text('已安装'), findsNWidgets(2));
    expect(find.text('打开桌面端'), findsNWidgets(2));
    expect(find.text('需要处理'), findsNothing);
    expect(find.text('安装独立命令行'), findsNothing);
    expect(find.text('升级到 0.154.0'), findsNothing);
    await tester.tap(find.text('打开桌面端').first);
    await tester.pumpAndSettle();
    expect(find.text('0.154.0'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(service.openAppCalls, 0);
    expect(service.installedTargets, isEmpty);
  });

  testWidgets('2026-09-16 · 升级失败:弹框除了错误码还要给一句能照做的下一步', (tester) async {
    // 异步 operation 失败不抛异常,批处理项以前只带 errorCode,弹框里就只剩
    // 一行 LCT-…-TARGET_IN_USE,用户不知道要先退出桌面端。
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        supportedMethods: const {
          'install.plan',
          'install.execute',
          'operation.get',
          'verify.execute',
          'catalog.apply',
        },
        desktopAvailableVersion: '26.999.1',
      ),
    );
    service.startInstallResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.running,
      stage: 'downloading',
    );
    service.pollResponse = _operation(
      kind: LocalCodingOperationKind.install,
      state: LocalCodingOperationState.failed,
      stage: 'installing',
      errorCode: 'LCT-CODEX_DESKTOP-INSTALL-TARGET_IN_USE',
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开桌面端').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('升级并打开'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    expect(find.text('升级失败'), findsOneWidget);
    expect(find.text('错误码 LCT-CODEX_DESKTOP-INSTALL-TARGET_IN_USE'),
        findsOneWidget);
    expect(
        find.text('请先完全退出 Codex 桌面端再升级（新版应用名是 ChatGPT，退出后再点一次）'), findsWidgets);
  });

  testWidgets('2026-09-15 · 只做升级不做回退:目录给了可回退版本,卡片也不出现回退', (tester) async {
    final service = _FakeOperations(
      inspect: () async => _snapshot(
        authorized: true,
        supportedMethods: const {
          'install.plan',
          'install.execute',
          'operation.get',
          'catalog.apply',
        },
        rollbackVersion: '0.152.0',
      ),
    );
    await _pumpPage(tester, service);
    await tester.pumpAndSettle();

    expect(find.text('Codex'), findsOneWidget);
    expect(find.textContaining('回退'), findsNothing);
    expect(find.text('更多'), findsNothing);
  });
}

LocalCodingRequirements _requirements(LocalCodingTarget target,
        {List<String> issues = const []}) =>
    LocalCodingRequirements(
        target: target,
        version: '1.0',
        platform: 'darwin',
        arch: 'arm64',
        minOs: '14.0',
        osVersion: '13.6',
        downloadSizeBytes: 1024,
        requiredFreeBytes: 2 * 1024 * 1024 * 1024,
        availableFreeBytes: 1024 * 1024 * 1024,
        downloadHost: 'example.test',
        installLocationKind: 'applications',
        satisfied: issues.isEmpty,
        issues: issues);

// Select a real menu option with isolated fixture credentials. Switching applies directly.
Future<void> _configureFromMenu(WidgetTester tester, {bool expectUpgrade = false}) async {
  rootBundle.clear();
  final root = Directory.systemTemp.createTempSync('tool-menu-config-');
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (_) async => root.path);
  ModelServiceStore.clearApiKeyMemoryCache();
  addTearDown(() {
    ModelServiceStore.clearApiKeyMemoryCache();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    root.deleteSync(recursive: true);
  });
  await tester.runAsync(() async {
    const store = ModelServiceStore();
    await store.saveProviders(const [AiProviderConfig(
      id: 'menu-test', name: '测试服务', enabled: true, keyVerified: true,
      baseUrl: 'https://model.example/v1', models: [
        AiModelConfig(id: 'test-model', modelId: 'gpt-demo', displayName: '测试模型'),
      ])]);
    await store.setApiKey('menu-test', 'test-only-key');
  });
  final container = ProviderScope.containerOf(tester.element(find.byType(LocalCodingToolsPage)));
  container.invalidate(modelProvidersProvider);
  await tester.pumpAndSettle();
  await _chooseService(tester, LocalCodingVendor.codex, '测试服务');
  await tester.pump();
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
  }
  expect(find.byKey(const ValueKey('api-settings-model-button')), findsNothing);
  expect(find.text('升级并切换'), expectUpgrade ? findsOneWidget : findsNothing);

}

Future<void> _chooseService(
    WidgetTester tester, LocalCodingVendor vendor, String label) async {
  await tester.tap(find.byKey(ValueKey('tool-service-${vendor.name}')));
  await tester.pump();
  await tester.tap(find.text(label).last);
  await tester.pump();
}

Future<void> _pumpPage(
  WidgetTester tester,
  LocalCodingToolsOperations service, {
  LocalCodingBridgeSessionFactory? apiSettingsSessionFactory,
  ModelServiceStore? modelStore,
  ModelCatalog? catalog,
  Future<bool> Function(LocalCodingVendor)? engineProbe,
  Future<bool> Function(LocalCodingVendor)? installationProbe,
  ValueNotifier<bool>? hidePage,
  void Function(String, bool)? onEvidence,
}) async {
  // 两张卡各两行比原型高;放大测试视口,让所有按钮都在可点击范围内。
  tester.view.physicalSize = const Size(1280, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localCodingToolsServiceProvider.overrideWithValue(service),
        employeeInstallationProbeProvider.overrideWithValue(installationProbe ?? (_) async => true),
        employeeEngineProbeProvider.overrideWithValue(engineProbe ?? (vendor) async {
          if (service is _FakeOperations &&
              (service.installedTargets.contains(vendor.cliTarget) ||
               (await service._inspect()).tools[vendor.cliTarget]?.uiState == LocalCodingToolUiState.installedUnmanaged)) {
            return true;
          }
          return false;
        }),
        if (modelStore != null) modelServiceStoreProvider.overrideWithValue(modelStore),
        providerKeyTesterProvider.overrideWithValue(_MenuKeyTester()),
        modelCatalogProvider.overrideWith((ref) async => catalog ?? _testCatalog),
      ],
      child: MaterialApp(
        builder: BotToastInit(),
        navigatorObservers: [BotToastNavigatorObserver()],
        home: TaskGuideScope(registry: TaskGuideRegistry(),
            onEvidence: onEvidence ?? (id, complete) {}, onActivate: (_) {},
            child: ValueListenableBuilder<bool>(
              valueListenable: hidePage ?? const AlwaysStoppedAnimation(false),
              builder: (_, hidden, __) => hidden ? const SizedBox.shrink() : LocalCodingToolsPage(
                apiSettingsSessionFactory: apiSettingsSessionFactory ?? FakeFactory()))),
      ),
    ),
  );
  await tester.pump();
}

LocalCodingToolsSnapshot _snapshot({
  required bool authorized,
  bool insufficientBalance = false,
  bool registrationAvailable = true,
  LocalCodingComponentState? claudeHost,
  bool localizedClaude = false,
  WorkBuddyStatus? workBuddy,
  LocalCodingTarget? policyConflictTarget,
  LocalCodingToolUiState toolUiState =
      LocalCodingToolUiState.installedUnmanaged,
  LocalCodingToolUiState desktopUiState =
      LocalCodingToolUiState.installedUnmanaged,
  Map<LocalCodingTarget, LocalCodingToolUiState> targetStates = const {},
  Set<String> supportedMethods = const {},
  String toolErrorCode = '',
  LocalCodingCurrentService currentService = LocalCodingCurrentService.official,
  LocalCodingCurrentService? desktopCurrentService,
  String globalVerificationLevel = '',
  String desktopGlobalVerificationLevel = '',
  bool globalDrifted = false,
  bool desktopSupportsEnable = true,
  // 契约 §2.7.4 · 只落在 Codex 命令行上的目录字段。
  String availableVersion = '',
  String desktopAvailableVersion = '',
  LocalCodingVendor updateVendor = LocalCodingVendor.codex,
  // 2026-09-16 · 接管安装:Codex 命令行是 npm 装的,ReadyAgent可以接管到这个版本。
  String adoptVersion = '',
  String rollbackVersion = '',
  String desktopErrorCode = '',
  // 契约 §2.7(B3):文件指向ReadyAgent但没有切换记录时 global_switched 为 false。
  bool? globalSwitched,
  // 2026-09-15 · Codex 命令行是 npm 装的 0.130.0,低于最低可切换版本 0.137.0。
  bool codexCliTooOld = false,
  // 2026-09-15 · 只作用在 Claude 桌面端上的检测错误码(如不支持第三方模型配置)。
  String claudeDesktopErrorCode = '',
  // 2026-09-15 · 上次验证连通的时间(ISO 8601),服务连接行显示它。
  String globalLastVerifiedAt = '',
  // 契约 §2.7 network.* · 系统代理状态(老 Bridge 不回时为 null)。
  LocalCodingProxyStatus? proxyStatus,
}) {
  LocalCodingToolUiState stateOf(LocalCodingTarget target) =>
      targetStates[target] ?? (target.isDesktop ? desktopUiState : toolUiState);
  const deviceId = '11111111-1111-4111-8111-111111111111';
  String versionFor(LocalCodingTarget target) => switch (target) {
        LocalCodingTarget.codexCli => codexCliTooOld ? '0.130.0' : '0.153.4',
        LocalCodingTarget.claudeCli => '2.1.263',
        LocalCodingTarget.codexDesktop => '26.623.141536',
        LocalCodingTarget.claudeDesktop => '1.46388.4',
        LocalCodingTarget.workBuddyDesktop => '5.11.3',
      };
  return LocalCodingToolsSnapshot(
    workBuddy: workBuddy,
    deviceId: deviceId,
    insufficientBalance: insufficientBalance,
    environment: 'prod',
    credentialStatus: LocalCodingCredentialStatus(
      identityPresent: true,
      authorizationPresent: authorized,
      deviceId: deviceId,
      environment: authorized ? 'prod' : '',
      targets: authorized
          ? const {
              LocalCodingTarget.codexCli,
              LocalCodingTarget.claudeCli,
            }
          : const {},
    ),
    tools: {
      if (workBuddy?.tool case final tool?) tool.target: tool,
      for (final target in LocalCodingTarget.profileTargets)
        target: LocalCodingToolState(
          target: target,
          generation: 1,
          uiState: stateOf(target),
          components: target == LocalCodingTarget.claudeDesktop && claudeHost != null
              ? [LocalCodingComponent(id: localizedClaude
                      ? LocalCodingComponent.claudeZhOffline
                      : LocalCodingComponent.claudeCodeHost,
                  state: claudeHost, version: '2.1.260')]
              : const [],
          installedVersion: stateOf(target) ==
                  LocalCodingToolUiState.notInstalled
              ? ''
              : versionFor(target),
          installSource: codexCliTooOld && target == LocalCodingTarget.codexCli
              ? 'npm'
              : 'official',
          verificationLevel: 'l0',
          errorCode: switch (target) {
            LocalCodingTarget.codexCli => codexCliTooOld
                ? 'LCT-CODEX_CLI-DETECT-VERSION_TOO_OLD'
                : toolErrorCode,
            LocalCodingTarget.codexDesktop => desktopErrorCode,
            LocalCodingTarget.claudeDesktop => claudeDesktopErrorCode,
            _ => '',
          },
          nextActions: const ['detect'],
          supportsEnable: target.isDesktop
              ? desktopSupportsEnable &&
                  !(target == LocalCodingTarget.claudeDesktop &&
                      claudeDesktopErrorCode.isNotEmpty)
              : !(codexCliTooOld && target == LocalCodingTarget.codexCli),
          minimumVersion: codexCliTooOld && target == LocalCodingTarget.codexCli
              ? '0.137.0'
              : '',
          adoptVersion:
              target == LocalCodingTarget.codexCli ? adoptVersion : '',
          availableVersion: target == updateVendor.cliTarget
              ? availableVersion
              : target == updateVendor.desktopTarget
                  ? desktopAvailableVersion
                  : '',
          updateAvailable: (target == updateVendor.cliTarget &&
                  availableVersion.isNotEmpty) ||
              (target == updateVendor.desktopTarget &&
                  desktopAvailableVersion.isNotEmpty),
          rollbackVersion:
              target == LocalCodingTarget.codexCli ? rollbackVersion : '',
        ),
    },
    configurations: {
      for (final target in LocalCodingTarget.profileTargets)
        target: LocalCodingConfigurationStatus(
          target: target,
          state: LocalCodingConfigurationState.notConfigured,
          verificationLevel: 'l0',
          nextActions: const ['switch_global'],
          globalRevision: 'original-config',
          policyConflict: target == policyConflictTarget,
          errorCode: target == policyConflictTarget
              ? 'LCT-CLAUDE_CLI-CONFIG-POLICY_CONFLICT'
              : '',
          currentService: target.isDesktop
              ? (desktopCurrentService ?? currentService)
              : currentService,
          globalSwitched: globalSwitched ??
              (target.isDesktop
                      ? (desktopCurrentService ?? currentService)
                      : currentService) ==
                  LocalCodingCurrentService.readyagent,
          globalBackupAvailable: (target.isDesktop
                  ? (desktopCurrentService ?? currentService)
                  : currentService) ==
              LocalCodingCurrentService.readyagent,
          globalDrifted: globalDrifted,
          globalVerificationLevel: target.isDesktop
              ? desktopGlobalVerificationLevel
              : globalVerificationLevel,
          globalLastVerifiedAt: globalLastVerifiedAt,
        ),
    },
    expectedProfileVersions: {
      for (final target in LocalCodingTarget.profileTargets)
        target: '${target.scopeTarget.id}-v1',
    },
    registrationAvailable: registrationAvailable,
    supportedMethods: supportedMethods,
    proxyStatus: proxyStatus,
  );
}

class _FakeOperations implements LocalCodingToolsOperations {
  _FakeOperations({
    required Future<LocalCodingToolsSnapshot> Function() inspect,
    Future<LocalCodingToolsSnapshot> Function()? register,
    Future<LocalCodingToolsSnapshot> Function(LocalCodingTarget)? enable,
    Future<LocalCodingLaunchResult?> Function(LocalCodingTarget)? launch,
    Future<LocalCodingToolsSnapshot> Function(LocalCodingTarget)?
        switchToReadyAgent,
    Future<LocalCodingToolsSnapshot> Function(LocalCodingTarget)?
        restoreOfficial,
    Future<LocalCodingLaunchResult> Function(LocalCodingTarget)? openApp,
  })  : _inspect = inspect,
        _register = register,
        _enable = enable,
        _launch = launch,
        _switchToReadyAgent = switchToReadyAgent,
        _restoreOfficial = restoreOfficial,
        _openApp = openApp;

  final Future<LocalCodingToolsSnapshot> Function() _inspect;
  final Future<LocalCodingToolsSnapshot> Function()? _register;
  final Future<LocalCodingToolsSnapshot> Function(LocalCodingTarget)? _enable;
  final Future<LocalCodingLaunchResult?> Function(LocalCodingTarget)? _launch;
  final Future<LocalCodingToolsSnapshot> Function(LocalCodingTarget)?
      _switchToReadyAgent;
  final Future<LocalCodingToolsSnapshot> Function(LocalCodingTarget)?
      _restoreOfficial;
  final Future<LocalCodingLaunchResult> Function(LocalCodingTarget)? _openApp;
  final inspectedVendors = <LocalCodingVendor>[];
  @override
  Future<LocalCodingToolsSnapshot> inspectVendor(LocalCodingVendor vendor, {
    bool checkUpdates = true,
    void Function(LocalCodingInspectProgress)? onProgress,
  }) {
    inspectedVendors.add(vendor);
    return _inspect();
  }

  int inspectCalls = 0;
  int registerCalls = 0;
  int enableCalls = 0;
  LocalCodingTarget? enabledTarget;
  int launchCalls = 0;
  LocalCodingTarget? launchedTarget;
  LocalCodingLaunchMode? launchedMode;

  @override
  Future<LocalCodingToolsSnapshot> inspect({
    void Function(LocalCodingInspectProgress progress)? onProgress,
  }) {
    inspectCalls++;
    return _inspect();
  }

  @override
  Future<LocalCodingToolsSnapshot> registerOrRotate() {
    registerCalls++;
    return (_register ?? _inspect)();
  }

  @override
  Future<LocalCodingToolsSnapshot> enable(LocalCodingTarget target) {
    enableCalls++;
    enabledTarget = target;
    return (_enable ?? (_) => _inspect())(target);
  }

  @override
  Future<LocalCodingLaunchResult?> launch(
    LocalCodingTarget target, {
    LocalCodingLaunchMode mode = LocalCodingLaunchMode.managed,
  }) {
    launchCalls++;
    launchedTarget = target;
    launchedMode = mode;
    return (_launch ?? (_) async => null)(target);
  }

  @override
  Future<void> removeAuthorization() async {}

  int reconnectCalls = 0;

  @override
  Future<bool> reconnectIfSameIdentity() async {
    reconnectCalls++;
    return false;
  }

  final requirementTargets = <LocalCodingTarget>[];
  Future<LocalCodingRequirements> Function(LocalCodingTarget)?
      requirementsOverride;

  @override
  Future<LocalCodingRequirements> requirements(LocalCodingTarget target) async {
    requirementTargets.add(target);
    if (requirementsOverride != null) return requirementsOverride!(target);
    return _requirements(target);
  }

  LocalCodingOperation? startInstallResponse;
  final List<LocalCodingTarget> installedTargets = [];

  @override
  Future<LocalCodingOperation> startInstall(
    LocalCodingTarget target, {
    LocalCodingInstallMode mode = LocalCodingInstallMode.install,
    String? component,
  }) async {
    if (component != null) {
      installedComponents.add('${target.id}:$component');
      final error = componentInstallError;
      if (error != null) throw error;
      return startInstallResponse ?? (throw UnimplementedError());
    }
    installedTargets.add(target);
    installModes.add(mode);
    return startInstallResponse ?? (throw UnimplementedError());
  }

  final List<LocalCodingInstallMode> installModes = [];
  final List<String> installedComponents = [];
  Object? componentInstallError;

  @override
  Future<LocalCodingOperation> startVerify(
    LocalCodingTarget target, {
    LocalCodingVerifyScope scope = LocalCodingVerifyScope.overlay,
  }) async {
    startVerifyCalls++;
    lastVerifyScope = scope;
    verifiedTargets.add(target);
    return startVerifyResponse ?? (throw UnimplementedError());
  }

  int startVerifyCalls = 0;
  LocalCodingVerifyScope? lastVerifyScope;
  LocalCodingOperation? startVerifyResponse;
  final List<LocalCodingTarget> verifiedTargets = [];

  @override
  Future<LocalCodingToolsSnapshot> switchToReadyAgent(
      LocalCodingTarget target) async {
    switchCalls++;
    switchedTargets.add(target);
    final handler = _switchToReadyAgent;
    if (handler == null) throw UnimplementedError();
    return handler(target);
  }

  int switchCalls = 0;
  final List<LocalCodingTarget> switchedTargets = [];

  @override
  Future<LocalCodingToolsSnapshot> restoreOfficial(
      LocalCodingTarget target) async {
    restoreCalls++;
    restoredTargets.add(target);
    final handler = _restoreOfficial;
    if (handler == null) throw UnimplementedError();
    return handler(target);
  }

  int restoreCalls = 0;
  final List<LocalCodingTarget> restoredTargets = [];

  final modelRefreshes = <LocalCodingTarget>[];
  Future<void> Function(LocalCodingTarget, Future<bool> Function())? onModelRefresh;

  @override
  Future<String?> refreshDesktopModels(
    LocalCodingTarget target, {
    required Future<bool> Function() confirmDesktopRestart,
  }) async {
    modelRefreshes.add(target);
    await onModelRefresh?.call(target, confirmDesktopRestart);
    return null;
  }

  @override
  Future<LocalCodingLaunchResult> openApp(
    LocalCodingTarget target, {
    Future<bool> Function()? confirmDesktopRestart,
  }) async {
    openAppCalls++;
    openedTarget = target;
    if (offerRestart) restartChoice = await confirmDesktopRestart?.call();
    final handler = _openApp;
    if (handler == null) throw UnimplementedError();
    return handler(target);
  }

  bool offerRestart = false;
  bool? restartChoice;
  int openAppCalls = 0;
  LocalCodingTarget? openedTarget;

  @override
  Future<LocalCodingToolsSnapshot> applyProxyFix() async {
    proxyFixCalls++;
    return await _inspect();
  }

  int proxyFixCalls = 0;

  LocalCodingOperation? pollResponse;

  /// 需要按形态给不同轮询结果时用(优先于 [pollResponse]);配合 [verifiedTargets]。
  LocalCodingOperation Function()? pollHandler;

  @override
  Future<LocalCodingOperation> pollOperation(String operationId) async =>
      pollHandler?.call() ?? pollResponse ?? (throw UnimplementedError());

  /// v3.11 · 关闭进度弹框绝不能触发取消,这里记账供断言。
  final List<String> cancelledOperations = [];

  @override
  Future<LocalCodingOperation> cancelOperation(String operationId) async {
    cancelledOperations.add(operationId);
    throw UnimplementedError();
  }

  @override
  Future<LocalCodingToolsSnapshot> removeConfiguration(
    LocalCodingTarget target,
  ) async =>
      throw UnimplementedError();

  @override
  Future<LocalCodingToolsSnapshot> repairConfiguration(
    LocalCodingTarget target,
  ) async =>
      throw UnimplementedError();

  @override
  Future<LocalCodingDiagnostics> diagnostics(LocalCodingTarget target) async =>
      diagnosticsResponse ?? (throw UnimplementedError());

  Map<String, dynamic>? reportedClientInfo;
  String? reportReference = 'feedback-uuid-0001';

  @override
  Future<String?> reportDiagnostics({
    required String title,
    required String description,
    required Map<String, dynamic> clientInfo,
  }) async {
    reportedClientInfo = clientInfo;
    return reportReference;
  }

  LocalCodingDiagnostics? diagnosticsResponse;
}

LocalCodingOperation _operation({
  LocalCodingTarget target = LocalCodingTarget.codexCli,
  required LocalCodingOperationKind kind,
  required LocalCodingOperationState state,
  required String stage,
  LocalCodingProgressKind progressKind = LocalCodingProgressKind.indeterminate,
  int? progressValue,
  bool cancellable = false,
  String errorCode = '',
  String errorDetail = '',
  Map<String, dynamic>? result,
}) {
  return LocalCodingOperation(
    operationId: 'op-1',
    target: target,
    kind: kind,
    state: state,
    stage: stage,
    progressKind: progressKind,
    progressValue: progressValue,
    cancellable: cancellable,
    nextActions: const [],
    errorCode: errorCode,
    errorDetail: errorDetail,
    result: result,
  );
}

LocalCodingProxyStatus _uncoveredProxy() => LocalCodingProxyStatus.fromJson({
      'supported': true,
      'system_proxy': {'enabled': true, 'endpoint': '127.0.0.1:1088'},
      'covered': {'user_env': false, 'system_bypass': false},
      'direct_reachable': true,
      'needs_fix': true,
      'env_needs_fix': true,
    });

class _MenuKeyTester extends ProviderKeyTester {
  @override
  Future<ProviderKeyTestResult> test({required AiEndpointType endpointType,
      required String baseUrl, required String apiKey, Map<String,String> customHeaders = const {}}) async =>
      const ProviderKeyTestResult.ok('OK', firstTextModel: 'chat');
}

class _MenuStore extends ModelServiceStore {
  List<AiProviderConfig> providers = const [
    AiProviderConfig(id: '302', name: '302.AI', enabled: true, keyVerified: true, baseUrl: 'https://example.test', models: [AiModelConfig(id: 'm', modelId: 'm', displayName: 'M')]),
    AiProviderConfig(id: 'bee', name: 'BeeBridge', enabled: true, keyVerified: true, baseUrl: 'https://bee.example', models: [AiModelConfig(id: 'm', modelId: 'm', displayName: 'M')]),
    AiProviderConfig(id: 'off', name: '未开启服务'),
  ];
  final keys = <String, String>{};
  bool failSave = false;
  @override
  Future<List<AiProviderConfig>> loadProviders() async => providers;
  @override
  Future<void> saveProviders(List<AiProviderConfig> value) async {
    if (failSave) throw StateError('fixture disk failure');
    providers = value;
  }
  @override
  Future<void> setApiKey(String id, String key) async { keys[id] = key; }
  @override
  Future<String?> getApiKey(String id) async => keys[id];
  @override
  Future<void> deleteApiKey(String id) async { keys.remove(id); }
}

class _MetadataFactory implements LocalCodingBridgeSessionFactory {
  final session = _MetadataSession();
  @override
  Future<LocalCodingBridgeSession> open() async => session;
}

class _MetadataSession extends FakeSession implements LocalCodingSwitchRollback {
  Completer<void>? pause;
  int rollbacks = 0;
  @override
  Future<LocalCodingConfigurationStatus> configurationStatus(LocalCodingTarget target) async =>
      _snapshot(authorized: true).configurationFor(target);
  @override
  Future<void> rollbackProfile(LocalCodingTarget target, String revision) async {
    expect(values[target]?['profile_version'], revision);
    values.remove(target);
    rollbacks++;
  }
  int saveCalls = 0;
  final values = <LocalCodingTarget, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>> byokSettings({required LocalCodingTarget target,
    String? baseUrl, String? model, List<String>? desktopModels, String? apiKey, bool save = false, bool delete = false}) async {
    if (save) { saveCalls++; values[target] = {'base_url': baseUrl?.replaceFirst(RegExp(r'/+$'), ''),
      'model': model, 'profile_version': '${target.scopeTarget.id}-v1', 'key_configured': true}; }
    if (save) await pause?.future;
    return values[target] ?? {};
  }
}

class _WorkBuddyFactory implements LocalCodingBridgeSessionFactory {
  final session = _WorkBuddySession();
  @override
  Future<LocalCodingBridgeSession> open() async => session;
}

class _WorkBuddySession extends FakeSession implements WorkBuddyBridgeSession {
  String connection = 'ok';
  List<dynamic>? applied;
  bool opened = false;
  @override
  Set<String> get supportedMethods => {...super.supportedMethods, 'workbuddy.models'};

  @override
  Future<Map<String, dynamic>> workBuddyModels(Map<String, dynamic> request) async {
    switch (request['action']) {
      case 'apply':
        applied = request['models'] as List<dynamic>;
      case 'remove':
        applied = null;
      case 'open':
        opened = true;
    }
    return {'installation': 'installed_unmanaged', 'version': '5.11.3',
      if (request['check_connection'] == true) 'connection': connection,
      'models': {'other': 1, if (applied != null) 'provider_id': 'test'}};
  }
}
