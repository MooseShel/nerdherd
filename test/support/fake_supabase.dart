// A real SupabaseClient wired to an in-memory HTTP server.
//
// Tests register responses per (method, path) and then assert on the exact
// requests the app made. Nothing leaves the machine.
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart';

class RecordedRequest {
  RecordedRequest(this.method, this.url, this.body);
  final String method;
  final Uri url;
  final String body;

  String get path => url.path;
  dynamic get json => body.isEmpty ? null : jsonDecode(body);
}

typedef FakeHandler = http.Response Function(RecordedRequest req);

class FakeSupabase {
  FakeSupabase() {
    client = SupabaseClient(
      'https://fake.supabase.test',
      'anon-key',
      httpClient: MockClient(_handle),
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
  }

  late final SupabaseClient client;
  final List<RecordedRequest> requests = [];
  final Map<String, FakeHandler> _routes = {};

  static const userId = '11111111-1111-1111-1111-111111111111';

  /// Register a response for `METHOD /path` (exact path match).
  void on(String method, String path, FakeHandler handler) =>
      _routes['${method.toUpperCase()} $path'] = handler;

  void onJson(String method, String path, Object? body, {int status = 200}) =>
      on(method, path, (_) => jsonResponse(body, status: status));

  /// PostgREST-style error (what a RAISE EXCEPTION in an RPC returns).
  void onPgError(String method, String path, String message,
          {String code = 'P0001', int status = 400}) =>
      onJson(method, path,
          {'code': code, 'message': message, 'details': null, 'hint': null},
          status: status);

  List<RecordedRequest> to(String path) =>
      requests.where((r) => r.path == path).toList();

  Future<void> signIn({String id = userId}) async {
    String b64(Map<String, dynamic> m) =>
        base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
    final exp =
        DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
            1000;
    final token = '${b64({'alg': 'HS256', 'typ': 'JWT'})}.${b64({
          'sub': id,
          'exp': exp,
          'role': 'authenticated'
        })}.sig';
    await client.auth.recoverSession(jsonEncode({
      'access_token': token,
      'refresh_token': 'refresh',
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': id,
        'aud': 'authenticated',
        'email': 'student@example.test',
        'app_metadata': {},
        'user_metadata': {},
        'created_at': '2026-01-01T00:00:00Z',
      },
    }));
  }

  Future<http.Response> _handle(http.Request request) async {
    final req = RecordedRequest(request.method, request.url, request.body);
    requests.add(req);
    final handler = _routes['${request.method} ${request.url.path}'];
    final res = handler == null
        ? jsonResponse({
            'message': 'No fake route for ${request.method} ${request.url.path}'
          }, status: 404)
        : handler(req);
    // Real responses carry their request; postgrest relies on it.
    return http.Response.bytes(res.bodyBytes, res.statusCode,
        headers: res.headers, request: request);
  }

  static http.Response jsonResponse(Object? body, {int status = 200}) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json; charset=utf-8'});
}
