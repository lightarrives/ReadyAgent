String? formatBeeBridgeBalance(Object? quota, Object? unit) {
  if (quota is! num || unit is! num || !unit.isFinite || unit <= 0) {
    return null;
  }
  // The server specifies quota units per USD; always label that currency
  // explicitly, independent of the console's local display preference.
  final dollars = quota / unit;
  if (!dollars.isFinite) return null;
  final absolute = dollars.abs();
  final amount = absolute.toStringAsFixed(2);
  if (absolute > 0 && amount == '0.00') {
    return dollars < 0 ? '>-\$0.01' : '<\$0.01';
  }
  return '${dollars < 0 ? '-' : ''}\$$amount';
}
