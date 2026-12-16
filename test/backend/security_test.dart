// Live security regression tests against the Supabase backend.
//
// Opt-in: set RUN_BACKEND_TESTS=1 (scripts/check.ps1 -Backend does this).
// Credentials come from the environment or the local .env file:
// SUPABASE_URL, SUPABASE_ANON_KEY, TEST_USER_EMAIL, TEST_USER_PASSWORD.
//
// Safe to run against production: every check is either a read or an
// operation that must be REFUSED. The few writes use values that would be
// harmless to the test user's own row if a rule ever regressed (one cent
// less, one review more), so a failure can never grant money or privileges.
@Tags(['backend'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

Map<String, String> _loadEnv() {
  final env = <String, String>{};
  final file = File('.env');
  if (file.existsSync()) {
    for (final line in file.readAsLinesSync()) {
      final i = line.indexOf('=');
      if (line.trim().startsWith('#') || i <= 0) continue;
      env[line.substring(0, i).trim()] = line.substring(i + 1).trim();
    }
  }
  env.addAll(Platform.environment);
  return env;
}

const _publicColumns = {
  'user_id',
  'full_name',
  'avatar_url',
  'bio',
  'intent_tag',
  'current_classes',
  'is_tutor',
  'is_verified_tutor',
  'is_business_owner',
  'hourly_rate',
  'university_id',
  'average_rating',
  'review_count',
  'study_style_social',
  'study_style_temporal',
  'is_active',
  'last_updated',
};

const _nearbyColumns = {
  'user_id',
  'full_name',
  'avatar_url',
  'bio',
  'is_tutor',
  'is_verified_tutor',
  'is_business_owner',
  'current_classes',
  'intent_tag',
  'university_id',
  'average_rating',
  'review_count',
  'hourly_rate',
  'study_style_social',
  'study_style_temporal',
  'lat',
  'long',
  'last_updated',
};

const _stranger = '00000000-0000-0000-0000-000000000001';

void main() {
  final env = _loadEnv();
  final enabled = env['RUN_BACKEND_TESTS'] == '1';
  final url = env['SUPABASE_URL'] ?? '';
  final anon = env['SUPABASE_ANON_KEY'] ?? '';
  final email = env['TEST_USER_EMAIL'] ?? '';
  final password = env['TEST_USER_PASSWORD'] ?? '';
  final skip = !enabled
      ? 'set RUN_BACKEND_TESTS=1 to run live backend checks'
      : (url.isEmpty || anon.isEmpty || email.isEmpty || password.isEmpty)
          ? 'missing SUPABASE_URL/SUPABASE_ANON_KEY/TEST_USER_* credentials'
          : null;

  late String token;
  late String me;

  Map<String, String> headers({bool user = true, Map<String, String>? extra}) =>
      {
        'apikey': anon,
        'Content-Type': 'application/json',
        if (user) 'Authorization': 'Bearer $token',
        ...?extra,
      };

  Future<http.Response> get(String path, {bool user = true}) =>
      http.get(Uri.parse('$url$path'), headers: headers(user: user));

  Future<http.Response> post(String path, Object body,
          {bool user = true, Map<String, String>? extra}) =>
      http.post(Uri.parse('$url$path'),
          headers: headers(user: user, extra: extra), body: jsonEncode(body));

  Future<http.Response> patch(String path, Object body) =>
      http.patch(Uri.parse('$url$path'),
          headers: headers(extra: {'Prefer': 'return=minimal'}),
          body: jsonEncode(body));

  dynamic body(http.Response r) => r.body.isEmpty ? null : jsonDecode(r.body);

  /// A refused PostgREST call: an error code, never 2xx.
  void expectRefused(http.Response r, {String? code, String? message}) {
    expect(r.statusCode, greaterThanOrEqualTo(400), reason: r.body);
    final b = body(r) as Map<String, dynamic>;
    if (code != null) expect(b['code'], code, reason: r.body);
    if (message != null) {
      expect(b['message'], contains(message), reason: r.body);
    }
  }

  setUpAll(() async {
    if (skip != null) return;
    final r = await http.post(
      Uri.parse('$url/auth/v1/token?grant_type=password'),
      headers: {'apikey': anon, 'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password}),
    );
    expect(r.statusCode, 200, reason: 'test user sign-in failed');
    final b = jsonDecode(r.body) as Map<String, dynamic>;
    token = b['access_token'] as String;
    me = (b['user'] as Map<String, dynamic>)['id'] as String;
  });

  group('profile privacy', () {
    test('signed-out callers cannot read profiles or the public view',
        () async {
      final p =
          await get('/rest/v1/profiles?select=user_id&limit=5', user: false);
      if (p.statusCode == 200) expect(body(p), isEmpty);
      expectRefused(
          await get('/rest/v1/public_profiles?select=user_id&limit=1',
              user: false),
          code: '42501');
    }, skip: skip);

    test('a user can read only their own full profile row', () async {
      final r = await get('/rest/v1/profiles?select=user_id,wallet_balance');
      expect(r.statusCode, 200);
      final rows = body(r) as List;
      expect(rows.map((e) => e['user_id']).toSet(), {me});
    }, skip: skip);

    test('the public view exposes exactly the allow-listed columns', () async {
      final r = await get('/rest/v1/public_profiles?select=*&limit=20');
      expect(r.statusCode, 200);
      for (final row in (body(r) as List).cast<Map<String, dynamic>>()) {
        expect(row.keys.toSet(), _publicColumns);
      }
    }, skip: skip);

    test('nearby peers return only public columns and need a login', () async {
      const args = {'p_lat': 29.76, 'p_long': -95.37, 'p_active_minutes': 120};
      expectRefused(
          await post('/rest/v1/rpc/get_nearby_peers', args, user: false));
      final r = await post('/rest/v1/rpc/get_nearby_peers', args);
      expect(r.statusCode, 200, reason: r.body);
      for (final row in (body(r) as List).cast<Map<String, dynamic>>()) {
        expect(_nearbyColumns.containsAll(row.keys), isTrue, reason: '$row');
        expect(row['user_id'], isNot(me));
      }
    }, skip: skip);
  });

  group('protected profile fields', () {
    test('users cannot change their own wallet balance', () async {
      final cur = (body(await get(
              '/rest/v1/profiles?select=wallet_balance&user_id=eq.$me'))
          as List)[0]['wallet_balance'] as num;
      expectRefused(
          await patch('/rest/v1/profiles?user_id=eq.$me',
              {'wallet_balance': cur - 0.01}),
          code: '42501');
    }, skip: skip);

    test('users cannot change their own rating or review count', () async {
      final cur = (body(
              await get('/rest/v1/profiles?select=review_count&user_id=eq.$me'))
          as List)[0]['review_count'] as int;
      expectRefused(
          await patch(
              '/rest/v1/profiles?user_id=eq.$me', {'review_count': cur + 1}),
          code: '42501');
    }, skip: skip);
  });

  group('reviews', () {
    test('cannot post a review as someone else', () async {
      expectRefused(
          await post('/rest/v1/reviews',
              {'reviewer_id': _stranger, 'reviewee_id': me, 'rating': 5}),
          code: '42501');
    }, skip: skip);

    test('cannot review yourself', () async {
      expectRefused(
          await post('/rest/v1/reviews',
              {'reviewer_id': me, 'reviewee_id': me, 'rating': 5}),
          code: '22023');
    }, skip: skip);
  });

  group('money RPCs', () {
    test('cannot pay on behalf of another user', () async {
      expectRefused(
          await post('/rest/v1/rpc/process_payment', {
            'p_sender_id': _stranger,
            'p_receiver_id': me,
            'p_amount': 1,
            'p_description': 'security test',
          }),
          message: 'Sender must be the current user');
    }, skip: skip);

    test('withdrawals reject non-positive amounts', () async {
      expectRefused(
          await post('/rest/v1/rpc/request_withdrawal', {'p_amount': 0}),
          message: 'Invalid amount');
    }, skip: skip);

    test('server-only functions are not callable by users', () async {
      final calls = <String, Map<String, dynamic>>{
        'handle_successful_payment': {
          'p_user_id': me,
          'p_amount': 1,
          'p_stripe_id': 'pi_security_test'
        },
        'cron_secret_matches': {'p_secret': 'x' * 40},
        'invoke_batch_function': {'p_name': 'proximity-matcher'},
        'refresh_profile_rating': {'p_user': me},
        'process_sponsorship_renewals': {},
        'process_scheduled_deletions': {},
      };
      for (final e in calls.entries) {
        expectRefused(await post('/rest/v1/rpc/${e.key}', e.value),
            code: '42501');
      }
    }, skip: skip);
  });

  group('edge functions', () {
    test('batch jobs reject anonymous, user and fake-scheduler callers',
        () async {
      for (final f in ['proximity-matcher', 'compute-compatibility']) {
        final none = await http.post(Uri.parse('$url/functions/v1/$f'));
        final asUser = await post('/functions/v1/$f', {});
        final fakeCron = await http.post(Uri.parse('$url/functions/v1/$f'),
            headers: {'x-cron-secret': 'f' * 64});
        expect([
          none.statusCode,
          asUser.statusCode,
          fakeCron.statusCode
        ], everyElement(401), reason: f);
      }
    }, skip: skip);

    test('stripe-payment requires a signed-in user', () async {
      final r = await post(
          '/functions/v1/stripe-payment', {'amount': 1, 'mode': 'payment'},
          user: false, extra: {'Authorization': 'Bearer $anon'});
      expect(r.statusCode, 401);
    }, skip: skip);

    test('stripe-payment web modes only redirect to allowed origins', () async {
      final r = await post('/functions/v1/stripe-payment',
          {'mode': 'portal', 'return_origin': 'https://evil.example'});
      expect(r.statusCode, 400);
    }, skip: skip);

    test('stripe-webhook rejects unsigned and forged events', () async {
      final unsigned = await http
          .post(Uri.parse('$url/functions/v1/stripe-webhook'), body: '{}');
      final forged = await http.post(
          Uri.parse('$url/functions/v1/stripe-webhook'),
          headers: {'stripe-signature': 't=1,v1=deadbeef'},
          body: '{}');
      expect(unsigned.statusCode, 400);
      expect(forged.statusCode, 400);
    }, skip: skip);

    test('push refuses arbitrary content from users', () async {
      final r = await post('/functions/v1/push', {
        'user_id': me,
        'title': 'spoofed',
        'body': 'spoofed',
      });
      expect(r.statusCode, anyOf(401, 403, 400, 404), reason: r.body);
    }, skip: skip);
  });
}
