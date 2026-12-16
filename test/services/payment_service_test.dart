import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:nerd_herd/services/logger_service.dart';
import 'package:nerd_herd/services/payment_service.dart';

import '../support/fake_supabase.dart';

class _Silent extends LogOutput {
  @override
  void output(OutputEvent event) {}
}

void main() {
  setUpAll(() => logger.initialize(output: _Silent()));

  late FakeSupabase fake;
  late PaymentService payments;

  setUp(() {
    fake = FakeSupabase();
    payments = PaymentService(fake.client);
  });

  group('withdraw', () {
    test('requires a signed-in user and calls nothing', () async {
      await expectLater(payments.withdraw(10), throwsA(isA<Exception>()));
      expect(fake.requests, isEmpty);
    });

    test('refuses locally when the balance is too low (no RPC)', () async {
      await fake.signIn();
      fake.onJson('GET', '/rest/v1/profiles', {'wallet_balance': 5});

      await expectLater(
        payments.withdraw(10),
        throwsA(predicate((e) => e.toString().contains('Insufficient funds'))),
      );
      expect(fake.to('/rest/v1/rpc/request_withdrawal'), isEmpty);
    });

    test('reads only the caller\'s own balance', () async {
      await fake.signIn();
      fake.onJson('GET', '/rest/v1/profiles', {'wallet_balance': 50});
      fake.onJson('POST', '/rest/v1/rpc/request_withdrawal', null);

      await payments.withdraw(20);

      final read = fake.to('/rest/v1/profiles').single;
      expect(read.url.queryParameters['user_id'], 'eq.${FakeSupabase.userId}');
      expect(read.url.queryParameters['select'], 'wallet_balance');
    });

    test('debits through the server RPC, never by writing the balance',
        () async {
      await fake.signIn();
      fake.onJson('GET', '/rest/v1/profiles', {'wallet_balance': 50});
      fake.onJson('POST', '/rest/v1/rpc/request_withdrawal', null);

      expect(await payments.withdraw(20), isTrue);

      expect(fake.to('/rest/v1/rpc/request_withdrawal').single.json,
          {'p_amount': 20.0});
      expect(fake.requests.where((r) => r.method == 'PATCH'), isEmpty);
    });

    test('wraps server errors', () async {
      await fake.signIn();
      fake.onJson('GET', '/rest/v1/profiles', {'wallet_balance': 50});
      fake.onPgError(
          'POST', '/rest/v1/rpc/request_withdrawal', 'Invalid amount');

      await expectLater(
        payments.withdraw(20),
        throwsA(predicate((e) =>
            e.toString().contains('Withdrawal failed') &&
            e.toString().contains('Invalid amount'))),
      );
    });
  });

  group('processPayment', () {
    test('zero amount is a no-op', () async {
      expect(await payments.processPayment('a', 'b', 0, 'free'), isTrue);
      expect(fake.requests, isEmpty);
    });

    test('sends the transfer to the process_payment RPC', () async {
      fake.onJson('POST', '/rest/v1/rpc/process_payment', null);

      await payments.processPayment('sender', 'receiver', 12.5, 'Tutoring');

      expect(fake.to('/rest/v1/rpc/process_payment').single.json, {
        'p_sender_id': 'sender',
        'p_receiver_id': 'receiver',
        'p_amount': 12.5,
        'p_description': 'Tutoring',
      });
    });

    test('maps insufficient funds to a friendly message', () async {
      fake.onPgError(
          'POST', '/rest/v1/rpc/process_payment', 'Insufficient funds');
      await expectLater(
        payments.processPayment('s', 'r', 10, 'x'),
        throwsA(predicate(
            (e) => e.toString() == 'Exception: Insufficient funds in wallet.')),
      );
    });

    test('surfaces other server errors', () async {
      fake.onPgError('POST', '/rest/v1/rpc/process_payment',
          'Sender must be the current user');
      await expectLater(
        payments.processPayment('s', 'r', 10, 'x'),
        throwsA(predicate((e) =>
            e.toString().contains('Payment failed') &&
            e.toString().contains('Sender must be the current user'))),
      );
    });
  });

  group('appointments', () {
    test('payAppointment sends only the appointment id', () async {
      fake.onJson('POST', '/rest/v1/rpc/pay_appointment', null);
      await payments.payAppointment('appt-1');
      expect(fake.to('/rest/v1/rpc/pay_appointment').single.json,
          {'p_appointment_id': 'appt-1'});
    });

    test('payAppointment maps insufficient funds', () async {
      fake.onPgError(
          'POST', '/rest/v1/rpc/pay_appointment', 'Insufficient funds');
      await expectLater(
        payments.payAppointment('appt-1'),
        throwsA(predicate(
            (e) => e.toString() == 'Exception: Insufficient funds in wallet.')),
      );
    });

    test('payAppointment surfaces other errors', () async {
      fake.onPgError(
          'POST', '/rest/v1/rpc/pay_appointment', 'Appointment already paid');
      await expectLater(
        payments.payAppointment('appt-1'),
        throwsA(predicate(
            (e) => e.toString().contains('Appointment already paid'))),
      );
    });

    test('refundPayment returns true on success', () async {
      fake.onJson('POST', '/rest/v1/rpc/refund_appointment', null);
      expect(await payments.refundPayment('appt-1'), isTrue);
      expect(fake.to('/rest/v1/rpc/refund_appointment').single.json,
          {'p_appointment_id': 'appt-1'});
    });

    test('refundPayment returns false when the server refuses', () async {
      fake.onPgError('POST', '/rest/v1/rpc/refund_appointment',
          'Completed appointments cannot be refunded');
      expect(await payments.refundPayment('appt-1'), isFalse);
    });
  });

  group('paySponsorship', () {
    test('requires a signed-in user', () async {
      await expectLater(
          payments.paySponsorship('spot', 20, 'x'), throwsA(isA<Exception>()));
      expect(fake.requests, isEmpty);
    });

    test('pays as the current user with the auto-renew choice', () async {
      await fake.signIn();
      fake.onJson('POST', '/rest/v1/rpc/pay_sponsorship', null);

      await payments.paySponsorship('spot-9', 20, 'Sponsor', autoRenew: true);

      expect(fake.to('/rest/v1/rpc/pay_sponsorship').single.json, {
        'p_user_id': FakeSupabase.userId,
        'p_spot_id': 'spot-9',
        'p_amount': 20.0,
        'p_description': 'Sponsor',
        'p_auto_renew': true,
      });
    });
  });

  group('getHistory', () {
    test('signed out returns an empty list without a request', () async {
      expect(await payments.getHistory(), isEmpty);
      expect(fake.requests, isEmpty);
    });

    test('loads the caller\'s transactions newest first', () async {
      await fake.signIn();
      fake.onJson('GET', '/rest/v1/transactions', [
        {
          'id': 't2',
          'user_id': FakeSupabase.userId,
          'amount': -15,
          'type': 'payment',
          'description': 'Tutoring',
          'created_at': '2026-12-02T10:00:00Z',
        },
        {
          'id': 't1',
          'user_id': FakeSupabase.userId,
          'amount': 50.5,
          'type': 'deposit',
          'created_at': '2026-12-01T10:00:00Z',
        },
      ]);

      final history = await payments.getHistory();

      final q = fake.to('/rest/v1/transactions').single.url.queryParameters;
      expect(q['user_id'], 'eq.${FakeSupabase.userId}');
      expect(q['order'], 'created_at.desc.nullslast');
      expect(history.map((t) => t.id), ['t2', 't1']);
      expect(history.first.amount, -15.0);
      expect(history.last.amount, 50.5);
      expect(history.last.description, isNull);
    });
  });

  group('deposit', () {
    test('requires a signed-in user', () async {
      await expectLater(payments.deposit(10), throwsA(isA<Exception>()));
      expect(fake.to('/functions/v1/stripe-payment'), isEmpty);
    });

    test('asks the payment function for a payment of the chosen amount',
        () async {
      await fake.signIn();
      fake.onJson('POST', '/functions/v1/stripe-payment',
          {'error': 'Amount must be between 1 and 500'},
          status: 400);

      await expectLater(payments.deposit(25), throwsA(isA<Exception>()));

      final body = fake.to('/functions/v1/stripe-payment').single.json;
      expect(body['amount'], 25.0);
      expect(body['mode'], 'payment');
    });
  });
}
