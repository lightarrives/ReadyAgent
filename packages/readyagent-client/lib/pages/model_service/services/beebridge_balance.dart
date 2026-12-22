import '../models/balance_reading.dart';

BalanceReading? beeBridgeBalance(Object? quota, Object? unit) {
  if (quota is! num || unit is! num || !unit.isFinite || unit <= 0) {
    return null;
  }
  // The server specifies quota units per USD; always label that currency
  // explicitly, independent of the console's local display preference.
  final dollars = quota / unit;
  if (!dollars.isFinite) return null;
  final absolute = dollars.abs();
  final amount = absolute.toStringAsFixed(2);
  final text = absolute > 0 && amount == '0.00'
      ? (dollars < 0 ? '>-\$0.01' : '<\$0.01')
      : '${dollars < 0 ? '-' : ''}\$$amount';
  return (amount: text, kind: '账户余额', depleted: quota <= 0);
}
