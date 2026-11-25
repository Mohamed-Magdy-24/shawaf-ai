/// Strongly-typed configuration class for Shawaf AI.
/// All environment overrides are passed strictly via --dart-define.
class AppConfig {
  const AppConfig._();

  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://127.0.0.1:8080',
  );

  static const String wsBaseUrl = String.fromEnvironment(
    'WS_BASE_URL',
    defaultValue: 'ws://127.0.0.1:8080/api/v1/ws',
  );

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
