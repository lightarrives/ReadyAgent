import 'dart:ffi';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';

import 'desktop_update_cache.dart';

/// Export an allowlist only. Do not persist native messages, paths, URL tokens
/// or arbitrary exception text. Keep only the current failure in memory.
class DesktopUpdateFailure {
  DesktopUpdateFailure({
    required this.stage,
    required this.reason,
    this.codes = const [],
    this.target,
    this.requiredBytes,
    this.availableBytes,
  });

  final DateTime time = DateTime.now().toUtc();
  final String stage;
  final String reason;
  final List<int> codes;
  final CachedDesktopUpdate? target;
  final int? requiredBytes;
  final int? availableBytes;

  static const messages = {
    'space': '磁盘可用空间不足，请清理空间后重试。',
    'tempPermission': '更新程序无法写入临时目录，请检查临时目录权限后重试。',
    'permission': '无法写入应用目录，请检查写入权限或联系管理员安装。',
    'authorization': '未完成安装授权，请重试并允许系统安装更新。',
    'feed': '安装器未能读取更新清单，请重新下载完整安装包。',
    'version': '安装器未找到适用的新版本，请重新检查更新或手动下载安装。',
    'extract': '安装包解压失败，请检查可用空间并重新下载。',
    'signature': '安装包签名或完整性校验失败，已停止安装。请重新下载。',
    'cache': '本地更新包缺失或校验未通过，请重新下载。',
    'transfer': '安装器读取本地更新包失败，请检查本机回环网络访问后重试。',
    'relaunch': '自动重启失败，请保存工作并完全退出应用，再打开 ReadyAgent 检查版本。',
    'bridge': '系统更新组件未能启动，请完全退出 ReadyAgent 后重试或手动安装。',
    'install': '系统更新组件未能完成安装，未提供更详细的原因。请重新下载或手动安装。',
    'download': '未能重新获取完整更新包，请检查网络或手动下载安装。',
    'termination': 'ReadyAgent 仍在运行，更新正在等待退出。请保存工作、处理未关闭的对话框，再重试安装。',
  };

  factory DesktopUpdateFailure.native(
      Map data, String stage, CachedDesktopUpdate? target) {
    final reason = data['reason'];
    final codes = data['codes'];
    return DesktopUpdateFailure(
      stage: stage,
      reason: data['event'] == 'notFound'
          ? 'version'
          : reason == 'location' || messages.containsKey(reason)
              ? reason as String
              : 'install',
      codes: codes is List ? codes.whereType<int>().take(8).toList() : const [],
      target: target,
      requiredBytes:
          data['requiredBytes'] is int ? data['requiredBytes'] : null,
      availableBytes:
          data['availableBytes'] is int ? data['availableBytes'] : null,
    );
  }

  String get code =>
      'UPDATE-${reason.toUpperCase()}${codes.isEmpty ? '' : '-${codes.join('-')}'}';

  String get message {
    if (reason == 'location') {
      return Platform.isMacOS
          ? '当前从只读或临时位置运行。请退出 ReadyAgent，在访达中将它拖到「应用程序」，再从那里打开并更新。'
          : '当前从只读或临时位置运行。请下载并运行安装包，安装到本机后重试。';
    }
    if (reason == 'space' && requiredBytes != null && availableBytes != null) {
      return '更新预计至少需要 ${(requiredBytes! / 1048576).ceil()} MiB，当前可用 ${availableBytes! ~/ 1048576} MiB。请清理空间后重试。';
    }
    return messages[reason] ?? messages['install']!;
  }

  Future<Map<String, Object?>> report() async {
    PackageInfo? current;
    try {
      current = await PackageInfo.fromPlatform();
    } catch (_) {
      // The report must work even if a native plugin failed to initialize.
    }
    return {
      'timeUtc': time.toIso8601String(),
      'platform': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'arch': Abi.current().toString(),
      'version': current?.version,
      'build': current?.buildNumber,
      if (target != null) ...{
        'targetVersion': target!.version,
        'targetBuild': target!.buildNumber,
        'package': target!.packageType,
        'archiveBytes': target!.size,
      },
      'stage': stage,
      'code': code,
      'message': message,
      if (availableBytes != null) 'availableBytes': availableBytes,
      if (requiredBytes != null) 'requiredBytes': requiredBytes,
    };
  }
}
