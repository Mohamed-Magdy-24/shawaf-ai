import 'package:flutter/foundation.dart' show kIsWeb;

/// Strongly-typed configuration class for Shawaf AI.
/// All environment overrides are passed strictly via --dart-define.
class AppConfig {
  const AppConfig._();

  static const String _defaultApi = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8080',
  );
  static const String _defaultWs = String.fromEnvironment(
    'WS_BASE_URL',
    defaultValue: 'ws://127.0.0.1:8080/api/v1/ws',
  );

  static const String _definedApi = String.fromEnvironment('API_BASE_URL');

  /// The page's own address when the web console is opened over https (the Caddy proxy serves the
  /// console and the API from one origin). Null for plain http, native apps and builds that were
  /// given an explicit API_BASE_URL, so those keep their old behaviour.
  static String? sameOriginServer(Uri page, {bool web = kIsWeb, String defined = _definedApi}) {
    if (!web || defined.isNotEmpty || page.scheme != 'https' || page.host.isEmpty) return null;
    return page.origin;
  }

  static String? _runtimeServer;

  /// Set by the user's saved server address (see ServerSettings). Null means use the build default.
  static void setServer(String? httpBase) => _runtimeServer = httpBase;

  /// True when the user has chosen a server address themselves.
  static bool get hasRuntimeServer => _runtimeServer != null;


  static String get apiBaseUrl => _runtimeServer ?? sameOriginServer(Uri.base) ?? _defaultApi;

  static String get wsBaseUrl {
    final s = _runtimeServer ?? sameOriginServer(Uri.base);
    if (s == null) return _defaultWs;
    return '${s.replaceFirst(RegExp('^http'), 'ws')}/api/v1/ws';
  }

  /// True only in a build made for screen recordings (--dart-define=RECORDING_BUILD=true).
  /// The product build never sets it, so the recording aids below do nothing there.
  static const bool recordingBuild = bool.fromEnvironment('RECORDING_BUILD');

  /// Recording aid: slows the theme reveal to this many ms when the page is opened with
  /// ?themeRevealMs=2500. Always null in the product build.
  static Duration? get themeRevealOverride {
    if (!recordingBuild) return null;
    final ms = int.tryParse(Uri.base.queryParameters['themeRevealMs'] ?? '');
    if (ms == null || ms < 100 || ms > 10000) return null;
    return Duration(milliseconds: ms);
  }

  static const String appTitle = 'Shawaf AI';
}
