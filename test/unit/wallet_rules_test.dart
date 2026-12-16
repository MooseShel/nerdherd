import 'package:flutter_test/flutter_test.dart';
import 'package:nerd_herd/utils/wallet_rules.dart';

void main() {
  group('parseMoney', () {
    test('accepts plain, decimal, dollar-sign and comma input', () {
      expect(parseMoney('20'), 20);
      expect(parseMoney('20.5'), 20.5);
      expect(parseMoney(r'$20'), 20);
      expect(parseMoney(' 1,000 '), 1000);
    });

    test('rounds to cents', () {
      expect(parseMoney('10.555'), 10.56);
      expect(parseMoney('0.001'), 0);
    });

    test('rejects things that are not money', () {
      for (final bad in [
        '',
        ' ',
        'abc',
        '-5',
        '1e3',
        'NaN',
        'Infinity',
        '1.2.3',
        '.5'
      ]) {
        expect(parseMoney(bad), isNull, reason: bad);
      }
    });
  });

  group('checkDeposit (matches the server 1..500 limit)', () {
    test('accepts the boundaries', () {
      expect(checkDeposit('1').amount, 1);
      expect(checkDeposit('500').amount, 500);
      expect(checkDeposit(r'$25.50').amount, 25.5);
    });

    test('rejects outside the boundaries', () {
      for (final bad in ['0', '0.99', '500.01', '1000', '-1', 'ten']) {
        final c = checkDeposit(bad);
        expect(c.isValid, isFalse, reason: bad);
        expect(c.error, contains(r'$1 and $500'));
      }
    });
  });

  group('checkWithdrawal', () {
    test('accepts up to the balance', () {
      expect(checkWithdrawal('25', 25).amount, 25);
      expect(checkWithdrawal('0.01', 25).amount, 0.01);
    });

    test('rejects more than the balance', () {
      expect(checkWithdrawal('25.01', 25).error, 'Amount exceeds balance');
    });

    test('rejects zero, negative and garbage with a message', () {
      for (final bad in ['0', '-5', '', 'abc']) {
        final c = checkWithdrawal(bad, 100);
        expect(c.isValid, isFalse, reason: bad);
        expect(c.error, isNotEmpty);
      }
    });
  });
}
