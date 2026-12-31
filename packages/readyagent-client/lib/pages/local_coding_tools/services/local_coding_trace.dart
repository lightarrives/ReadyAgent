import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math';

import 'package:package_info_plus/package_info_plus.dart';

import '../models/local_coding_models.dart';

/// One UI action may use multiple short-lived Bridge processes. The operation
/// id joins their private reports. Never put RPC payloads or error text here.
class LocalCodingTrace {
  LocalCodingTrace._(this.action, this.vendor, this._testDirectory);

  LocalCodingTrace.prepareSwitch(String vendor) : this._('switch', vendor, null);

  Future<T> scope<T>(Future<T> Function() body) =>
      runZoned(body, zoneValues: {_zoneKey: this});

  final String action;
  final String vendor;
  final Directory? _testDirectory;
  final String id = List.generate(
      12, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  static final _random = Random.secure();
  static final _zoneKey = Object();
  static LocalCodingTrace? get current =>
      Zone.current[_zoneKey] as LocalCodingTrace?;
  static final _safeLabel = RegExp(r'^[a-zA-Z0-9_.-]{1,80}$');
  static final _safeVersion = RegExp(r'^\d+(\.\d+){1,4}([+-]\d+)?$');
  static final _versionInMessage =
      RegExp(r'\bv?\d{1,8}(?:\.\d{1,8}){1,4}(?:[+-]\d{1,8})?\b');
  static final _file = RegExp(r'^client-\d+-[a-f0-9]{24}\.json$');
  final _steps = <String>[];
  final _timer = Stopwatch()..start();
  Map<String, Object?>? _discovery;
  String? _app;
  List<String>? _origin;
  String? _failure;
  DateTime? _failedAt;

  static Future<void> run(
      String action, String vendor, Future<void> Function() body,
      {Directory? testDirectory, LocalCodingTrace? prepared}) async {
    final trace = prepared ?? LocalCodingTrace._(action, vendor, testDirectory);
    assert(trace.action == action && trace.vendor == vendor);
    if (action == 'switch') trace.step('selected');
    try {
      await trace.scope(body);
    } catch (e, stack) {
      trace.fail('unhandled', stack);
      rethrow;
    } finally {
      if (action == 'switch' && _safeLabel.hasMatch(vendor) &&
          const bool.fromEnvironment('READYAGENT_SWITCH_TIMINGS')) {
        trace.step('foreground.done');
        developer.log('$vendor ${trace._steps.join(' | ')}', name: 'ReadyAgent.switch');
      }
      if (trace._failure != null) await trace._save();
    }
  }

  void step(String name, {String? version}) {
    if (version != null && _safeVersion.hasMatch(version)) _app = version;
    if (!_safeLabel.hasMatch(name)) return;
    if (_steps.isNotEmpty && _steps.last.endsWith(' $name')) return;
    if (_steps.length == 96) _steps.removeAt(0);
    _steps.add('${_timer.elapsedMilliseconds}ms $name');
  }

  // Only inferred Claude routes have a Dart-side compatibility preflight.
  // Omit tenant paths, query strings, response text and arbitrary headers.
  void claudePreflight({required String baseUrl, required String apiKey,
      required DateTime started, required int? status, required String? requestId,
      required int? rows, required int matches, required bool cached}) {
    final uri = Uri.parse(baseUrl);
    bool safe(String value) =>
        !value.toLowerCase().contains(apiKey.trim().toLowerCase()) &&
        !RegExp(r'sk-|token|bearer|secret|password|api[_-]?key', caseSensitive: false)
            .hasMatch(value);
    final host = uri.host;
    final prefix = const {'', '/', '/v1', '/v1/'}.contains(uri.path) ? '' : '/…';
    _discovery = {
      'protocol': 'anthropic',
      'method': 'GET',
      'startedAt': started.toIso8601String(),
      'durationMs': DateTime.now().toUtc().difference(started).inMilliseconds,
      if (host.length <= 150 && safe(host))
        'endpoint': '${uri.scheme}://${uri.hasPort ? '$host:${uri.port}' : host}$prefix/v1/models',
      if (status != null) 'httpStatus': status,
      if (requestId != null && RegExp(r'^[a-zA-Z0-9_-]{6,96}$').hasMatch(requestId) &&
          safe(requestId)) 'requestId': requestId,
      'complete': rows != null,
      if (rows != null) 'rowsReceived': rows,
      if (rows != null) 'enabledMatches': matches,
      'outcome': rows == null ? 'request_failed' : rows == 0 ? 'empty_data' :
          matches == 0 ? 'no_enabled_match' : 'received',
      if (rows != null && matches == 0)
        'cache': cached ? 'verified_same_profile' : 'not_used',
    };
  }

  void fail(String code, StackTrace stack) {
    if (!_safeLabel.hasMatch(code)) code = 'unknown';
    step(code);
    _failure ??= code;
    _failedAt ??= DateTime.now().toUtc();
    // Keep source locations only. No file:// prefix, arguments or exception
    // body, even for a malformed response from a provider.
    _origin ??=
        RegExp(r'[a-zA-Z0-9_]+\.dart:\d+(?::\d+)?|#[0-9]+\s+abs\s+[a-fA-F0-9]+')
            .allMatches(stack.toString())
            .take(48)
            .map((m) => m[0]!)
            .toList();
  }

  Directory? get _directory {
    if (_testDirectory != null) return _testDirectory;
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    final home =
        Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'];
    if (home == null || !Directory(home).isAbsolute) return null;
    return Directory([
      home,
      'Library',
      'Application Support',
      'com.lightarrives.readyagent',
      'local-coding-tools',
      'state',
      'errors'
    ].join(Platform.pathSeparator));
  }

  Map<String, Object?> get _report => {
        'time': _failedAt?.toIso8601String(),
        'operationId': id,
        'os': Platform.operatingSystem,
        'app': _app,
        'action': action,
        'vendor': vendor,
        'code': _failure,
        'steps': _steps,
        if (_discovery != null) 'modelDiscovery': _discovery,
        'stack': _origin,
      };

  // Archived Bridge records are redacted at source. Never attach an
  // unrelated attempt, a raw gateway response or arbitrary exception text.
  static Future<List<int>> exportDiagnostics(
      LocalCodingDiagnostics failure, LocalCodingToolState? tool,
      {Directory? testDirectory}) async {
    final target = failure.target;
    final trace =
        LocalCodingTrace._('diagnostics', target.vendor.name, testDirectory);
    final time = DateTime.tryParse(failure.occurredAt)?.toUtc();
    final code = failure.errorCode;
    final kind = failure.kind;
    final stage = failure.stage;
    final reports = <Map<String, dynamic>>[];
    if (time != null && !failure.isEmpty) {
      try {
        reports.addAll(await _archives(trace._directory, (data) {
          if (data['target'] != target.id ||
              data['code'] != code ||
              data['kind'] != kind ||
              data['stage'] != stage ||
              data['time'] is! String) {
            return false;
          }
          final stamp = DateTime.tryParse(data['time'] as String)?.toUtc();
          // diagnostics.get_latest has second precision. Ambiguous attempts
          // within one second are omitted rather than guessed.
          return stamp != null &&
              stamp.millisecondsSinceEpoch ~/ 1000 ==
                  time.millisecondsSinceEpoch ~/ 1000;
        }));
      } on FileSystemException {
        // A missing or unreadable archive must not prevent local export.
      }
    }
    PackageInfo? app;
    try {
      app = await PackageInfo.fromPlatform();
    } catch (_) {
      // Platform plugins may be unavailable while recovering from a failure.
    }
    final detail = failure.errorDetail;
    // Only the local install checker emits these short messages. Omit
    // third-party text, command output and anything resembling a path.
    final localDetection = kind == 'install' &&
        stage == 'detecting' &&
        detail.length <= 150 &&
        RegExp(r'^[一-龥。，、（） ]+$').hasMatch(detail
            .replaceAll('Claude Code', '')
            .replaceAll('Claude', '')
            .replaceAll(_versionInMessage, ''));
    return utf8.encode(const JsonEncoder.withIndent('  ').convert({
      'client': {
        'os': Platform.operatingSystem,
        'arch': Abi.current().toString().split('_').last,
        if (RegExp(r'^\d+\.\d+\.\d+(?:-dev|\+\d+)?$')
            .hasMatch(failure.bridgeVersion))
          'bridgeVersion': failure.bridgeVersion,
        if (app != null) 'app': '${app.version}+${app.buildNumber}',
        'target': target.id,
        if (time != null) 'time': time.toIso8601String(),
        if (_safeLabel.hasMatch(kind)) 'kind': kind,
        if (_safeLabel.hasMatch(stage)) 'stage': stage,
        if (RegExp(r'^LCT-[A-Z_]+-[A-Z_]+-[A-Z_]+$').hasMatch(code))
          'code': code,
        if (localDetection) 'detail': detail,
        if (kind == 'install' &&
            RegExp(r'^Windows HRESULT 0x[0-9a-fA-F]{8}$').hasMatch(detail))
          'nativeError': detail,
        if (localCodingRelayStatus(detail).isNotEmpty)
          'httpStatus': localCodingRelayStatus(detail),
        if (tool != null && tool.target == target)
          'snapshot': {
            'state': tool.uiState.name,
            if (_safeVersion.hasMatch(tool.installedVersion))
              'installed': tool.installedVersion,
            if (_safeVersion.hasMatch(tool.availableVersion))
              'available': tool.availableVersion,
            'components': {
              for (final c in tool.components)
                if (c.id == LocalCodingComponent.claudeCodeHost ||
                    c.id == LocalCodingComponent.claudeZhOffline)
                  c.id: {
                    'state': c.state.name,
                    if (_safeVersion.hasMatch(c.version)) 'version': c.version
                  },
            },
          },
      },
      'bridge': [
        if (reports.length == 1)
          {
            for (final key in const [
              'time', 'operationId', 'bridge', 'os', 'arch', 'target', 'kind',
              'stage', 'code', 'reason', 'session', 'stack', 'config',
              'modelDiscovery'
            ])
              if (reports.single.containsKey(key)) key: reports.single[key],
          },
      ],
    }));
  }

  static Future<List<Map<String, dynamic>>> _archives(
      Directory? dir, bool Function(Map<String, dynamic>) matches) async {
    final reports = <Map<String, dynamic>>[];
    final bridgeFile = RegExp(r'^bridge-\d+-\d+\.json$');
    if (dir != null &&
        await FileSystemEntity.type(dir.path, followLinks: false) ==
            FileSystemEntityType.directory) {
      await for (final file in dir.list(followLinks: false)) {
        if (file is! File || !bridgeFile.hasMatch(file.uri.pathSegments.last)) {
          continue;
        }
        try {
          if (await file.length() > 64 * 1024) continue;
          final data = jsonDecode(await file.readAsString());
          if (data is Map<String, dynamic> && matches(data)) {
            reports.add(data);
            if (reports.length == 16) break;
          }
        } on FormatException {
          continue;
        } on FileSystemException {
          // A concurrent retention sweep can remove a record.
          continue;
        }
      }
    }
    return reports;
  }

  /// The current action may still be unwinding when the dialog opens.
  /// Use its in-memory report and only the Bridge records with the same id.
  Future<List<int>> exportReport() async {
    final reports =
        await _archives(_directory, (data) => data['operationId'] == id);
    reports
        .sort((a, b) => a['time'].toString().compareTo(b['time'].toString()));
    return utf8.encode(const JsonEncoder.withIndent('  ').convert({
      'client': _report,
      'bridge': reports,
    }));
  }

  Future<void> _save() async {
    final dir = _directory;
    if (dir == null) return;
    try {
      await dir.create(recursive: true);
      if (await FileSystemEntity.type(dir.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return;
      }
      final now = _failedAt!;
      final bytes =
          utf8.encode(const JsonEncoder.withIndent('  ').convert(_report));
      if (bytes.length > 24 * 1024) return;
      final file = File.fromUri(
          dir.uri.resolve('client-${now.microsecondsSinceEpoch}-$id.json'));
      await file.create(exclusive: true);
      if (Platform.isMacOS) {
        final mode = await Process.run('/bin/chmod', ['600', file.path]);
        if (mode.exitCode != 0) {
          await file.delete();
          return;
        }
      }
      await file.writeAsBytes(bytes, flush: true);
      final files = await dir
          .list(followLinks: false)
          .where((f) => f is File && _file.hasMatch(f.uri.pathSegments.last))
          .toList();
      files.sort((a, b) => b.path.compareTo(a.path));
      for (final old in files.skip(16)) {
        await old.delete();
      }
    } on IOException {
      // Diagnostics must not mask the original failure.
    }
  }
}
