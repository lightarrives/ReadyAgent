import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexwork/layout/widgets/desktop_update_failure_dialog.dart';
import 'package:nexwork/layout/widgets/sidebar_update_controller.dart';
import 'package:nexwork/layout/widgets/sidebar_update_event.dart';
import 'package:nexwork/layout/widgets/sidebar_update_state.dart';
import 'package:readyagent_client/services/desktop_update_failure.dart';

void main() {
  test('install failures remain actionable even after cache restoration', () {
    final controller = SidebarUpdateController()
      ..markDownloadComplete(buildNumber: '110')
      ..markRestarting();
    controller.accept(SidebarUpdateEvent.fromMap({'event': 'installFailed'})!);
    controller.restoreSnapshot(
        pendingInstall: false,
        downloading: false,
        cacheReady: true,
        buildNumber: '110');
    expect(controller.stage, SidebarUpdateState.installFailed);
    expect(controller.primaryAction, SidebarUpdateAction.recover);
    controller.applyServerUpdateAvailability(true, latestBuildNumber: '111');
    expect(controller.primaryAction, SidebarUpdateAction.download);
  });

  for (final reason in [
    'location',
    'space',
    'permission',
    'signature',
    'install'
  ]) {
    testWidgets('update failure dialog shows $reason and recovery actions',
        (tester) async {
      tester.view.physicalSize = const Size(375, 520);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final error =
          DesktopUpdateFailure(stage: '安装前检查', reason: reason, codes: [1003]);
      UpdateRecovery? result;
      await tester.pumpWidget(MaterialApp(
          home: Builder(
              builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showDialog<UpdateRecovery>(
                        context: context,
                        builder: (_) =>
                            DesktopUpdateFailureDialog(failure: error));
                  },
                  child: const Text('open')))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text(error.message), findsOneWidget);
      expect(find.textContaining(error.code), findsOneWidget);
      expect(find.text('导出诊断日志'), findsOneWidget);
      expect(find.text('手动下载安装包'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final retry = reason == 'permission';
      await tester.tap(find.text(retry ? '重试安装' : '重新下载完整包'));
      await tester.pumpAndSettle();
      expect(result, retry ? UpdateRecovery.retry : UpdateRecovery.redownload);
    });
  }
}
