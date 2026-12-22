/// [depleted] is derived before rounding. Null means a plan window or an
/// unlimited key, neither of which provides evidence of an empty wallet.
typedef BalanceReading = ({String amount, String kind, bool? depleted});
