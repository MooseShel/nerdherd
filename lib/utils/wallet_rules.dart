/// Client-side wallet amount rules. The server enforces the same limits
/// (stripe-payment: 1..500; request_withdrawal: > 0 and <= balance); these
/// exist to give users a clear message before a round trip.
library;

const double kMinDeposit = 1;
const double kMaxDeposit = 500;

/// Result of validating a typed amount: either [amount] or [error].
class AmountCheck {
  const AmountCheck.ok(double this.amount) : error = null;
  const AmountCheck.fail(String this.error) : amount = null;
  final double? amount;
  final String? error;
  bool get isValid => amount != null;
}

/// Parses "20", "20.5", "$20", " 1,000 " into a positive amount rounded to
/// cents, or null if it is not a usable money amount.
double? parseMoney(String input) {
  final cleaned = input.trim().replaceAll(RegExp(r'[\$,\s]'), '');
  if (cleaned.isEmpty || !RegExp(r'^\d+(\.\d+)?$').hasMatch(cleaned)) {
    return null;
  }
  final value = double.parse(cleaned);
  return (value * 100).roundToDouble() / 100;
}

AmountCheck checkDeposit(String input) {
  final amount = parseMoney(input);
  if (amount == null || amount < kMinDeposit || amount > kMaxDeposit) {
    return const AmountCheck.fail('Enter an amount between \$1 and \$500');
  }
  return AmountCheck.ok(amount);
}

AmountCheck checkWithdrawal(String input, double balance) {
  final amount = parseMoney(input);
  if (amount == null || amount <= 0) {
    return const AmountCheck.fail('Enter an amount greater than \$0');
  }
  if (amount > balance) {
    return const AmountCheck.fail('Amount exceeds balance');
  }
  return AmountCheck.ok(amount);
}
