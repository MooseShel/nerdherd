import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';
import 'logger_service.dart';

/// Service to handle sending application logs to Supabase
class RemoteLoggerService {
  final SupabaseClient _supabase;

  RemoteLoggerService(this._supabase);

  static const int maxFieldLength = 2000;

  static final RegExp _jwtPattern = RegExp(r'eyJ[\w-]+\.[\w-]+\.[\w-]+');
  static final RegExp _bearerPattern =
      RegExp(r'(Bearer\s+)[A-Za-z0-9\-._~+/]+=*', caseSensitive: false);

  /// Strips obvious credentials (JWTs, bearer tokens) and truncates to
  /// [maxFieldLength] characters before anything leaves the device.
  @visibleForTesting
  static String? sanitize(String? input) {
    if (input == null) return null;
    var out = input
        .replaceAll(_jwtPattern, '[jwt]')
        .replaceAllMapped(_bearerPattern, (m) => '${m.group(1)}[redacted]');
    if (out.length > maxFieldLength) {
      out = '${out.substring(0, maxFieldLength)}...[truncated]';
    }
    return out;
  }

  /// Send an error log to the Supabase database
  Future<void> logRemote({
    required String level,
    required String message,
    dynamic error,
    StackTrace? stackTrace,
  }) async {
    try {
      final user = _supabase.auth.currentUser;

      final logData = {
        'user_id': user?.id,
        'level': level,
        'message': sanitize(message),
        'error_details': sanitize(error?.toString()),
        'stack_trace': sanitize(stackTrace?.toString()),
        'platform': kIsWeb ? 'web' : defaultTargetPlatform.name.toLowerCase(),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };

      await _supabase.from('debug_logs').insert(logData);
    } catch (e) {
      // If remote logging fails, we just print locally to avoid infinite recursion
      debugPrint('❌ Failed to send remote log: $e');
    }
  }
}

// Global variable for remote logger, initialized in main()
RemoteLoggerService? remoteLogger;

/// Helper extension for LoggerService to support remote logging
extension RemoteLogging on LoggerService {
  void remoteError(String message, {dynamic error, StackTrace? stackTrace}) {
    this.error(message, error: error, stackTrace: stackTrace);
    remoteLogger?.logRemote(
      level: 'error',
      message: message,
      error: error,
      stackTrace: stackTrace,
    );
  }

  void remoteFatal(String message, {dynamic error, StackTrace? stackTrace}) {
    fatal(message, error: error, stackTrace: stackTrace);
    remoteLogger?.logRemote(
      level: 'fatal',
      message: message,
      error: error,
      stackTrace: stackTrace,
    );
  }
}
