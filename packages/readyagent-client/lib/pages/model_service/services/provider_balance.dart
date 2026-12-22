import 'package:dio/dio.dart';

import '../models/ai_provider_config.dart';
import '../models/catalog_entry.dart';
import '../models/balance_reading.dart';
import 'beebridge_balance.dart';

export '../models/balance_reading.dart';

class ProviderBalance {
  static const _paths = {
    'beebridge': '/api/usage/token/',
    'new-api': '/api/usage/token/',
    'deepseek': '/user/balance',
    'moonshot': '/v1/users/me/balance',
    'stepfun': '/v1/accounts',
    '302ai': '/dashboard/balance',
    'gateway': '/v1/credits',
    'poe': '/usage/current_balance',
    'openrouter': '/api/v1/key',
    'minimax': '/v1/token_plan/remains',
    'minimax-global': '/v1/token_plan/remains',
    'zai': '/api/monitor/usage/quota/limit',
    'zhipu': '/api/monitor/usage/quota/limit',
  };

  static Uri? endpoint(AiProviderConfig config, CatalogProviderEntry? entry) {
    final path = _paths[config.catalogId];
    if (!config.enabled || path == null || entry == null) return null;
    final base = Uri.tryParse(config.baseUrl.trim());
    if (base == null ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment) {
      return null;
    }
    if (config.catalogId == 'new-api') {
      if (base.scheme != 'https' && base.scheme != 'http') return null;
      final prefix = base.path.replaceFirst(RegExp(r'/(v1/?)?$'), '');
      return base.replace(path: '$prefix$path');
    }
    final official = Uri.parse(entry.baseUrl);
    if (base.scheme != 'https' || base.origin != official.origin) return null;
    return base.replace(path: path);
  }

  static Future<BalanceReading> fetch(Dio dio, AiProviderConfig config, Uri uri,
      String key, CancelToken cancel) async {
    final id = config.catalogId!;
    final glm = id == 'zai' || id == 'zhipu';
    if ((id == 'minimax' || id == 'minimax-global') &&
        key.startsWith('sk-api-')) {
      uri = uri.replace(path: '/account/query_balance');
    }
    final response = await dio.getUri(
      uri,
      options: Options(headers: {
        ...config.customHeaders,
        'Authorization': glm ? key : 'Bearer $key',
      }, followRedirects: false),
      cancelToken: cancel,
    );
    if (id == 'beebridge') {
      final payload = response.data;
      if (payload is! Map ||
          (payload['code'] != true && payload['code'] != 0) ||
          payload['data'] is! Map) {
        throw const FormatException();
      }
      final account = payload['data']['user_quota'];
      if (account is! Map || account['total_available'] is! num) {
        throw const FormatException();
      }
      final status = await dio.getUri(uri.resolve('/api/status'),
          options: Options(followRedirects: false), cancelToken: cancel);
      final info = status.data;
      final unit = info is Map && info['data'] is Map
          ? info['data']['quota_per_unit']
          : null;
      final amount = beeBridgeBalance(account['total_available'], unit);
      if (amount == null) throw const FormatException();
      return amount;
    }
    return parse(id, response.data);
  }

  static num _number(dynamic raw) {
    final n = raw is num ? raw : num.tryParse(raw is String ? raw : '');
    if (n == null || !n.isFinite) throw const FormatException();
    return n;
  }

  static String _count(dynamic raw) {
    final n = _number(raw);
    return n
        .toStringAsFixed(n == n.truncate() ? 0 : 2)
        .replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  }

  static BalanceReading parse(String id, dynamic json) {
    if (json is! Map || json['success'] == false) throw const FormatException();
    final data = json['data'];
    BalanceReading money(dynamic raw, String symbol, {String kind = '账户余额'}) {
      final value = _number(raw);
      return (amount: '$symbol${value.toStringAsFixed(2)}', kind: kind, depleted: value <= 0);
    }
    switch (id) {
      case 'new-api':
        if (data['unlimited_quota'] == true) {
          return (amount: '未设限', kind: 'Key 额度', depleted: null);
        }
        if (data['unlimited_quota'] != false) throw const FormatException();
        final quota = _number(data['total_available']);
        return (amount: _count(quota), kind: 'Key 额度', depleted: quota <= 0);
      case 'deepseek':
        final balances = (json['balance_infos'] as List).map((row) {
          final currency = row['currency'] as String;
          final symbol = switch (currency) {
            'CNY' => '¥',
            'USD' => r'$',
            _ => '$currency '
          };
          return money(row['total_balance'], symbol);
        }).toList();
        if (balances.isEmpty) throw const FormatException();
        return (
          amount: balances.map((balance) => balance.amount).join(' / '),
          kind: '账户余额',
          depleted: balances.every((balance) => balance.depleted == true),
        );
      case 'moonshot':
        return money(data['available_balance'], '¥');
      case 'stepfun':
        return money(json['balance'], '¥');
      case '302ai':
        return money(data['balance'], r'$');
      case 'gateway':
        return money(json['balance'], r'$', kind: '团队额度');
      case 'poe':
        final points = _number(json['current_point_balance']);
        return (amount: '${_count(points)} 点', kind: '账户点数', depleted: points <= 0);
      case 'openrouter':
        if (data is! Map || !data.containsKey('limit_remaining')) {
          throw const FormatException();
        }
        final left = data['limit_remaining'];
        return left == null
            ? (amount: '未设限', kind: 'Key 额度', depleted: null)
            : money(left, r'$', kind: 'Key 额度');
      case 'zai':
      case 'zhipu':
        final limits =
            (data['limits'] as List).where((r) => r['type'] == 'TOKENS_LIMIT');
        if (limits.isEmpty) return (amount: '无套餐数据', kind: '套餐额度', depleted: null);
        final percent = _number(limits.first['percentage']);
        if (percent < 0 || percent > 100) throw const FormatException();
        return (amount: '${_count(100 - percent)}%', kind: '套餐窗口剩余', depleted: null);
      case 'minimax':
      case 'minimax-global':
        if (json['base_resp']?['status_code'] != 0) {
          throw const FormatException();
        }
        if (json.containsKey('available_amount')) {
          return money(json['available_amount'], id == 'minimax' ? '¥' : r'$');
        }
        final rows = (json['model_remains'] as List).where((r) =>
            (r['model_name'] as String).toLowerCase().startsWith('minimax-m'));
        if (rows.isEmpty) return (amount: '无文本套餐数据', kind: '套餐额度', depleted: null);
        final row = rows.first;
        if (row['current_interval_status'] == 3) {
          return (amount: '未设限', kind: '文本套餐窗口', depleted: null);
        }
        if (row['current_interval_status'] == 2) {
          return (amount: '0', kind: '文本套餐窗口', depleted: null);
        }
        final percent = row['current_interval_remaining_percent'];
        if (percent != null) {
          return (amount: '${_count(percent)}%', kind: '文本套餐窗口', depleted: null);
        }
        return (
          amount: _count(row['current_interval_usage_count']),
          kind: '文本套餐窗口', depleted: null
        );
      default:
        throw const FormatException();
    }
  }
}
