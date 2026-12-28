import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:readyagent_ui/utils/platform_utils.dart';
import 'app_update_service.dart';
import 'package:readyagent_client/config/app_config.dart';
import 'desktop_update_cache.dart';
import 'desktop_update_failure.dart';

enum DesktopUpdateCheckResult {
  unavailable,
  upToDate,
  downloaded,
  readyToRestart,
  installing,
  failed,
}

class DesktopUpdateState {
  const DesktopUpdateState({
    required this.pendingInstall,
    required this.pendingBuildNumber,
    required this.canCheckForUpdates,
    this.downloading = false,
    this.checking = false,
    this.cacheReady = false,
    this.nativeSessionActive = false,
  });

  const DesktopUpdateState.unavailable()
      : pendingInstall = false,
        pendingBuildNumber = '',
        canCheckForUpdates = false,
        downloading = false,
        checking = false,
        cacheReady = false,
        nativeSessionActive = false;

  factory DesktopUpdateState.fromMap(Map<Object?, Object?> map) {
    return DesktopUpdateState(
      pendingInstall: map['pendingInstall'] == true,
      pendingBuildNumber: (map['pendingBuildNumber'] as String?) ?? '',
      canCheckForUpdates: map['canCheckForUpdates'] == true,
      nativeSessionActive: map['sessionInProgress'] == true,
    );
  }

  final bool pendingInstall;
  final String pendingBuildNumber;
  final bool canCheckForUpdates;
  final bool downloading;
  final bool checking;
  final bool cacheReady;
  final bool nativeSessionActive;
}

/// 桌面端应用更新原生桥（macOS Sparkle / Windows WinSparkle），共用
/// `com.lightarrives.readyagent/update` 通道。
class DesktopUpdateCoordinator {
  DesktopUpdateCoordinator(
      {DesktopUpdateCache? cache,
      bool updatesEnabled = true,
      Future<AppUpdateInfo?> Function()? fetchInfo})
      : _updatesEnabled = updatesEnabled {
    if (cache != null) _cache = cache;
    if (fetchInfo != null) _fetchInfo = fetchInfo;
  }

  bool _updatesEnabled;

  Future<DesktopUpdateCheckResult>? _checkOperation;
  Future<bool>? _installOperation;
  int _nativeRevision = 0;
  CachedDesktopUpdate? _target;
  String _stage = '启动安装器';
  DesktopUpdateFailure? lastFailure;

  void _fail(DesktopUpdateFailure failure) {
    lastFailure = failure;
    _log('update failed stage=${failure.stage} code=${failure.code}');
    _updateEventsController.add({'event': 'installFailed', 'failure': failure});
  }

  var _cache = DesktopUpdateCache.local();
  Future<AppUpdateInfo?> Function() _fetchInfo =
      () => AppUpdateService().fetchUpdateInfo();
  Future<CachedDesktopUpdate?>? _preparation;
  int _lastLoggedProgressBucket = -1;
  String? _lastLoggedState;

  void _log(String message) {
    debugPrint('[Update] source=flutter $message');
  }

  @visibleForTesting
  Future<void> configureForTesting({
    required DesktopUpdateCache cache,
    required Future<AppUpdateInfo?> Function() fetchInfo,
  }) async {
    await _cache.close();
    _updatesEnabled = true;
    _cache = cache;
    _fetchInfo = fetchInfo;
    _preparation = null;
    _checkOperation = null;
    _installOperation = null;
    _nativeRevision = 0;
    _target = null;
    lastFailure = null;
    _lastLoggedProgressBucket = -1;
    _lastLoggedState = null;
  }

  final MethodChannel _channel =
      MethodChannel('com.lightarrives.readyagent/update');

  final StreamController<Map<String, dynamic>> _updateEventsController =
      StreamController<Map<String, dynamic>>.broadcast();

  /// macOS Sparkle 下载进度事件流（由 Swift 侧通过 invokeMethod 推送）。
  Stream<Map<String, dynamic>> get updateEvents =>
      _updateEventsController.stream;

  /// 桌面侧栏挂载时调用一次，注册 Swift→Dart 事件接收。
  void registerUpdateEventHandler() {
    if (!_updatesEnabled) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'updateEvent') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        final revision = ++_nativeRevision;
        final event = args['event'];
        if (event == 'windowsUpdateFound') {
          _stage = 'Windows 读取并校验本地安装包';
          return;
        }
        if (event == 'sparkleDownloadStarted') _stage = '读取本地安装包';
        if (event == 'installPreparing') _stage = '校验并解压安装包';
        if (event == 'installReady') _stage = '安装并重启';
        if (event == 'failed' || event == 'notFound') {
          _fail(DesktopUpdateFailure.native(args, _stage, _target));
          return;
        }
        if (event == 'installerLaunched') {
          _stage = '启动系统安装程序';
          _updateEventsController.add(args);
          return;
        }
        if (event == 'cancelled') {
          if (lastFailure != null) return;
          CachedDesktopUpdate? cached;
          try {
            cached = await _restoreCache();
          } catch (_) {
            // Publish the original failure even when storage cannot be read.
          }
          if (revision != _nativeRevision) return;
          if (cached != null) {
            _notifyReady(cached);
            return;
          }
        }
        _updateEventsController.add(args);
      }
    });
  }

  Future<CachedDesktopUpdate?> _restoreCache() async {
    try {
      return await _cache.restore();
    } catch (error) {
      _log('cache restore failed; error_type=${error.runtimeType}');
      rethrow;
    }
  }

  void _notifyReady(CachedDesktopUpdate cached) {
    _log('cache download complete; cache_package=${cached.packageType} '
        'version=${cached.version} build=${cached.buildNumber} '
        'size=${cached.size}');
    _updateEventsController.add({
      'event': 'downloadComplete',
      'buildNumber': cached.buildNumber,
      'version': cached.version
    });
  }

  Future<CachedDesktopUpdate?> _ensureCached(String? feedUrl) =>
      _preparation ??=
          _prepareCache(feedUrl).whenComplete(() => _preparation = null);

  Future<CachedDesktopUpdate?> _prepareCache(String? feedUrl,
      {bool forceFull = false}) async {
    _log('cache preparation started; cache_package=selecting');
    final cached = forceFull ? null : await _restoreCache();
    if (cached != null) {
      _log('cache restored; cache_package=${cached.packageType} '
          'version=${cached.version} build=${cached.buildNumber} '
          'size=${cached.size}');
    }
    AppUpdateInfo? info;
    try {
      info = await _fetchInfo();
    } catch (error) {
      if (cached == null) rethrow;
      _log('latest update query failed; cached_build=${cached.buildNumber} '
          'error_type=${error.runtimeType}');
      _notifyReady(cached);
      return cached;
    }
    if (info == null) {
      if (cached != null) {
        _notifyReady(cached);
        return cached;
      }
      throw StateError('暂时无法获取更新信息');
    }
    _log('server update; available=${info.isUpdateAvailable} '
        'current_version=${info.currentVersion} '
        'current_build=${info.currentBuildNumber} '
        'latest_version=${info.latestVersion} '
        'latest_build=${info.latestBuildNumber}');
    if (!info.isUpdateAvailable) {
      // 服务端说没有新版本时,缓存只有正好是那一版才值得留:否则它是已被取代或
      // 下线的包,留着会让卡片一直显示"可安装"却装不上(2026-09-16)。
      if (cached != null && cached.buildNumber == info.latestBuildNumber) {
        _notifyReady(cached);
        return cached;
      }
      return null;
    }
    final updateInfo = info;
    _lastLoggedProgressBucket = -1;
    _log('cache download started; cache_package=selecting '
        'current_version=${updateInfo.currentVersion} '
        'current_build=${updateInfo.currentBuildNumber} '
        'latest_version=${updateInfo.latestVersion} '
        'latest_build=${updateInfo.latestBuildNumber}');
    _updateEventsController.add({
      'event': 'downloadStarted',
      'buildNumber': updateInfo.latestBuildNumber,
    });
    try {
      final downloaded = await _cache.download(
          updateInfo,
          Uri.parse(
              AppConfig.communityEdition && updateInfo.appcastUrl.isNotEmpty
                  ? updateInfo.appcastUrl
                  : feedUrl ?? AppUpdateService.appcastUrl()),
          forceFull: forceFull,
          onProgress: (received, total, {required packageType}) {
        _updateEventsController.add({
          'event': 'downloadProgress',
          'buildNumber': updateInfo.latestBuildNumber,
          'receivedBytes': received,
          'totalBytes': total,
        });
        if (total > 0) {
          final bucket = (received * 10 ~/ total).clamp(0, 10);
          if (bucket != _lastLoggedProgressBucket || received >= total) {
            _lastLoggedProgressBucket = bucket;
            _log('cache download progress; cache_package=$packageType '
                'build=${updateInfo.latestBuildNumber} '
                'received=$received total=$total '
                'percent=${(received * 100 / total).toStringAsFixed(1)}');
          }
        }
      });
      _notifyReady(downloaded);
      return downloaded;
    } catch (error) {
      _log('cache download failed; cache_package=selected '
          'type=${error.runtimeType}');
      if (!forceFull) _updateEventsController.add({'event': 'failed'});
      rethrow;
    }
  }

  /// The profile menu, settings page, and sidebar all share this background
  /// check. It never opens Sparkle's own check window.
  Future<bool> checkAndDownloadUpdate({String? feedUrl}) async =>
      switch (await checkForUpdates(feedUrl: feedUrl)) {
        DesktopUpdateCheckResult.failed ||
        DesktopUpdateCheckResult.unavailable =>
          false,
        _ => true,
      };

  /// Returns the completed outcome, not merely whether a check was accepted.
  Future<DesktopUpdateCheckResult> checkForUpdates({String? feedUrl}) =>
      _checkOperation ??= _checkAndDownload(feedUrl: feedUrl)
          .whenComplete(() => _checkOperation = null);

  Future<DesktopUpdateCheckResult> _checkAndDownload({String? feedUrl}) async {
    if (!_updatesEnabled) return DesktopUpdateCheckResult.unavailable;
    if (!PlatformUtils.isDesktop) return DesktopUpdateCheckResult.failed;
    _log('manual check requested');
    try {
      final native = await _nativeState();
      if (native.pendingInstall || native.nativeSessionActive) {
        _log('manual check found pending install; '
            'build=${native.pendingBuildNumber}');
        return native.pendingInstall
            ? DesktopUpdateCheckResult.readyToRestart
            : DesktopUpdateCheckResult.installing;
      }
      final cached = await _ensureCached(feedUrl);
      if (cached == null) {
        _log('manual check completed; result=up_to_date');
        _updateEventsController.add({'event': 'notFound'});
        return DesktopUpdateCheckResult.upToDate;
      }
      _log('manual check completed; result=update_ready '
          'cache_package=${cached.packageType} version=${cached.version} '
          'build=${cached.buildNumber}');
      return DesktopUpdateCheckResult.downloaded;
    } catch (error) {
      _log('manual check failed; type=${error.runtimeType}');
      // Pages opened during a check also need a terminal event when its query
      // fails before any download events have been emitted.
      _updateEventsController.add({
        'event': 'failed',
        'message': '检查或下载更新失败，请稍后重试',
      });
      return DesktopUpdateCheckResult.failed;
    }
  }

  Future<bool> installUpdateInBackground({String? feedUrl}) =>
      _installOperation ??= _install(prepare: true, feedUrl: feedUrl)
          .whenComplete(() => _installOperation = null);

  Future<bool> _install(
      {required bool prepare,
      String? feedUrl,
      bool restartWhenReady = false}) async {
    if (!_updatesEnabled || !PlatformUtils.isDesktop) return false;
    lastFailure = null;
    _stage = '启动安装器';
    _nativeRevision++;
    try {
      final native = await _nativeState();
      bool started;
      if (native.pendingInstall) {
        _stage = '安装并重启';
        started =
            await _channel.invokeMethod<bool>('installPendingUpdate') ?? false;
      } else {
        if (native.nativeSessionActive) return true;
        if (prepare && await _ensureCached(feedUrl) == null) return false;
        _stage = '读取本地安装包';
        _target = await _restoreCache();
        final cached = _target;
        if (cached == null) {
          _fail(DesktopUpdateFailure(stage: _stage, reason: 'cache'));
          return false;
        }
        final url = await _cache.installationFeed(cached);
        _stage = _cache.platform == 'windows' ? 'Windows 检查本地更新清单' : '启动安装器';
        started =
            await _channel.invokeMethod<bool>('installUpdateInBackground', {
                  'feedUrl': url.toString(),
                  'archiveBytes': cached.size,
                  if (restartWhenReady) 'restartWhenReady': true,
                }) ??
                false;
      }
      if (!started && lastFailure == null) {
        _fail(DesktopUpdateFailure(
            stage: _stage, reason: 'bridge', target: _target));
      }
      return started;
    } catch (error) {
      if (error is PlatformException &&
          error.code == 'update_preflight' &&
          error.details is Map) {
        _fail(DesktopUpdateFailure.native(error.details, '安装前检查', _target));
      } else {
        _fail(_classify(error, 'bridge'));
      }
      return false;
    }
  }

  DesktopUpdateFailure _classify(Object error, String fallback) {
    final cause = error is DioException ? error.error : error;
    final code = cause is FileSystemException ? cause.osError?.errorCode : null;
    final reason = switch (code) {
      28 when !Platform.isWindows => 'space',
      112 || 39 when Platform.isWindows => 'space',
      1 || 13 when !Platform.isWindows => 'permission',
      5 when Platform.isWindows => 'permission',
      _ when cause is FormatException && cause.message.contains('SHA-256') =>
        'signature',
      _ when cause is FormatException => 'feed',
      _ when cause is SocketException && fallback == 'bridge' => 'transfer',
      _ => fallback,
    };
    return DesktopUpdateFailure(
        stage: _stage,
        reason: reason,
        target: _target,
        codes: [
          if (code != null) code,
          if (error is DioException && error.response != null)
            error.response!.statusCode ?? 0
        ]);
  }

  /// Explicit recovery must fetch a current feed and full package. Never
  /// silently fall back to the same cached bytes on a network failure.
  Future<DesktopUpdateCheckResult> redownload() {
    // An in-flight normal check may reuse the very package we need to replace.
    if (_checkOperation != null) {
      return Future.value(DesktopUpdateCheckResult.installing);
    }
    return _checkOperation =
        _redownload().whenComplete(() => _checkOperation = null);
  }

  Future<DesktopUpdateCheckResult> _redownload() async {
    if (!_updatesEnabled || !PlatformUtils.isDesktop) {
      return DesktopUpdateCheckResult.unavailable;
    }
    final state = await _nativeState();
    if (_installOperation != null ||
        state.nativeSessionActive ||
        state.pendingInstall ||
        _preparation != null) {
      return DesktopUpdateCheckResult.installing;
    }
    _stage = '重新下载完整安装包';
    _nativeRevision++;
    lastFailure = null;
    try {
      _preparation = _prepareCache(null, forceFull: true);
      final updated = await _preparation;
      if (updated == null) {
        _updateEventsController.add({'event': 'notFound'});
        return DesktopUpdateCheckResult.upToDate;
      }
      return DesktopUpdateCheckResult.downloaded;
    } catch (error) {
      _fail(_classify(error, 'download'));
      return DesktopUpdateCheckResult.failed;
    } finally {
      _preparation = null;
    }
  }

  Future<bool> installPendingUpdate({bool restartWhenReady = false}) =>
      _installOperation ??=
          _install(prepare: false, restartWhenReady: restartWhenReady)
              .whenComplete(() => _installOperation = null);

  Future<DesktopUpdateState> _nativeState() async {
    try {
      final value =
          await _channel.invokeMethod<Map<Object?, Object?>>('getUpdateState');
      return value == null
          ? const DesktopUpdateState.unavailable()
          : DesktopUpdateState.fromMap(value);
    } catch (_) {
      return const DesktopUpdateState.unavailable();
    }
  }

  Future<DesktopUpdateState> getUpdateState() async {
    if (!_updatesEnabled || !PlatformUtils.isDesktop) {
      return const DesktopUpdateState.unavailable();
    }
    final native = await _nativeState();
    if (native.pendingInstall || native.nativeSessionActive) {
      _logUpdateState(native, native, cacheState: 'not_checked');
      return native;
    }
    CachedDesktopUpdate? cached;
    try {
      cached = await _restoreCache();
    } catch (_) {
      _logUpdateState(native, native, cacheState: 'error');
      return native;
    }
    final state = cached == null
        ? DesktopUpdateState(
            pendingInstall: false,
            pendingBuildNumber: '',
            canCheckForUpdates:
                native.canCheckForUpdates && _preparation == null,
            downloading: _cache.isDownloading,
            checking: _preparation != null && !_cache.isDownloading,
          )
        : DesktopUpdateState(
            pendingInstall: true,
            pendingBuildNumber: cached.buildNumber,
            cacheReady: true,
            canCheckForUpdates: !_cache.isDownloading,
          );
    _logUpdateState(native, state,
        cacheState: cached == null ? 'unavailable' : 'ready', cached: cached);
    return state;
  }

  void _logUpdateState(DesktopUpdateState native, DesktopUpdateState state,
      {required String cacheState, CachedDesktopUpdate? cached}) {
    final message = 'state native_pending=${native.pendingInstall} '
        'cache_state=$cacheState cache_package=${cached?.packageType ?? 'none'} '
        'target_build=${state.pendingBuildNumber} '
        'delta_from_build=${cached?.deltaFromBuild ?? 'none'} '
        'ui_ready=${state.pendingInstall} checking=${state.checking} '
        'downloading=${state.downloading} '
        'can_check=${state.canCheckForUpdates}';
    if (_lastLoggedState != message) {
      _lastLoggedState = message;
      _log(message);
    }
  }

  Future<String?> updateFeedUrl() async {
    if (!_updatesEnabled || !PlatformUtils.isDesktop) {
      return null;
    }

    try {
      return await _channel.invokeMethod<String>('getUpdateFeedUrl');
    } catch (_) {
      return null;
    }
  }
}

/// Compatibility facade. All UI entry points share one coordinator.
class DesktopUpdateService {
  DesktopUpdateService._();
  static final _coordinator = DesktopUpdateCoordinator();
  static Stream<Map<String, dynamic>> get updateEvents =>
      _coordinator.updateEvents;
  static void registerUpdateEventHandler() =>
      _coordinator.registerUpdateEventHandler();
  static Future<bool> checkAndDownloadUpdate({String? feedUrl}) =>
      _coordinator.checkAndDownloadUpdate(feedUrl: feedUrl);
  static Future<DesktopUpdateCheckResult> checkForUpdates({String? feedUrl}) =>
      _coordinator.checkForUpdates(feedUrl: feedUrl);
  static Future<bool> installUpdateInBackground({String? feedUrl}) =>
      _coordinator.installUpdateInBackground(feedUrl: feedUrl);
  static Future<bool> installPendingUpdate({bool restartWhenReady = false}) =>
      _coordinator.installPendingUpdate(restartWhenReady: restartWhenReady);
  static DesktopUpdateFailure? get lastFailure => _coordinator.lastFailure;
  static Future<DesktopUpdateCheckResult> redownload() =>
      _coordinator.redownload();
  static Future<DesktopUpdateState> getUpdateState() =>
      _coordinator.getUpdateState();
  static Future<String?> updateFeedUrl() => _coordinator.updateFeedUrl();
  @visibleForTesting
  static Future<void> configureForTesting(
          {required DesktopUpdateCache cache,
          required Future<AppUpdateInfo?> Function() fetchInfo}) =>
      _coordinator.configureForTesting(cache: cache, fetchInfo: fetchInfo);
}
