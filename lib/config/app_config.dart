import 'package:flutter/foundation.dart';

/// Application configuration, injected at compile time.
///
/// Values come from `--dart-define-from-file=.env` (or `--dart-define=KEY=VAL`),
/// so no plain-text config file is bundled into the app. Example:
///
///   flutter run --dart-define-from-file=.env
///   flutter build ipa --release --dart-define-from-file=.env
///
/// See `.env.example` for the expected keys.
class AppConfig {
  static final AppConfig _instance = AppConfig._internal();
  factory AppConfig() => _instance;
  AppConfig._internal();

  static const String _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _supabaseAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY');
  static const String _environment =
      String.fromEnvironment('ENVIRONMENT', defaultValue: 'dev');
  static const String _stripePublishableKey =
      String.fromEnvironment('STRIPE_PUBLISHABLE_KEY');
  static const String _geminiApiKey = String.fromEnvironment('GEMINI_API_KEY');

  // Test credentials are compiled in only for debug builds. In release builds
  // `kDebugMode` is a compile-time false, so these constants are tree-shaken.
  static const String _testUserEmail =
      String.fromEnvironment('TEST_USER_EMAIL');
  static const String _testUserPassword =
      String.fromEnvironment('TEST_USER_PASSWORD');

  /// Kept for call-site compatibility; config is now compile-time.
  static Future<void> load() async {
    if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
      throw Exception(
          'Missing SUPABASE_URL / SUPABASE_ANON_KEY. Build with '
          '--dart-define-from-file=.env');
    }
  }

  /// Supabase project URL
  String get supabaseUrl => _supabaseUrl;

  /// Supabase anonymous key
  String get supabaseAnonKey => _supabaseAnonKey;

  /// Verbose/debug behaviour. Never true in release builds.
  bool get isDebug => kDebugMode;

  /// Environment name (dev, staging, prod)
  String get environment => _environment;

  /// Test user email (debug builds only)
  String? get testUserEmail =>
      kDebugMode && _testUserEmail.isNotEmpty ? _testUserEmail : null;

  /// Test user password (debug builds only)
  String? get testUserPassword =>
      kDebugMode && _testUserPassword.isNotEmpty ? _testUserPassword : null;

  /// Gemini API key (empty disables client-side AI features).
  String get geminiApiKey => _geminiApiKey;

  // Stripe publishable keys are designed to be public.
  static const String _kFallBackStripeKey =
      'pk_live_51StKjGIGVw8ZsVOV5QaVMtdk0Op7VLS5NrwzWVaf4LqspvOatT64VJYapCYLq7P2iiIt2PcIGQpir3V7IVBGtkis00bgnfZp9r';

  /// Stripe Publishable Key
  String get stripePublishableKey => _stripePublishableKey.isNotEmpty
      ? _stripePublishableKey
      : _kFallBackStripeKey;
}

// Global config instance
final appConfig = AppConfig();
