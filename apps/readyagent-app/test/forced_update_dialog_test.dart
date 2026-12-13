import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexwork/layout/widgets/forced_update_dialog.dart';
import 'package:nexwork/layout/widgets/sidebar_update_state.dart';

void main() {
  testWidgets('强制升级弹窗关不掉，并跟着升级进度切换按钮', (tester) async {
    final status = ValueNotifier<(SidebarUpdateState?, double?)>((null, null));
    var downloads = 0;
    var installs = 0;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showForcedUpdateDialog(context,
              version: '1.0.21',
              downloadUrl: 'https://file.zbwork.cn/readyagent/desktop/x.dmg',
              status: status,
              onDownload: () => downloads++,
              onInstall: () => installs++),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('需要升级后才能继续使用'), findsOneWidget);

    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    expect(await navigator.maybePop(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('需要升级后才能继续使用'), findsOneWidget);

    await tester.tap(find.text('立即升级'));
    expect(downloads, 1);

    status.value = (SidebarUpdateState.downloading, 0.4);
    await tester.pump();
    expect(find.textContaining('40%'), findsOneWidget);
    expect(find.text('立即升级'), findsNothing);

    status.value = (SidebarUpdateState.failed, null);
    await tester.pump();
    await tester.tap(find.text('重试'));
    expect(downloads, 2);

    status.value = (SidebarUpdateState.readyToRestart, null);
    await tester.pump();
    await tester.tap(find.text('立即重启升级'));
    expect(installs, 1);
    expect(find.text('下载安装包手动安装'), findsNothing);
  });
}
