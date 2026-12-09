import 'package:shared_preferences/shared_preferences.dart';

import 'app_config.dart';

/// The address of the Shawaf server this app talks to, chosen by the user at runtime.
/// It is not a secret, so it lives in ordinary preferences. Nothing is hard-coded for it.
class ServerSettings {
  const ServerSettings._();

  static const _key = 'server_base_url';
  static const _allowCleartextKey = 'server_allow_cleartext';

  /// The port of the secure console and API on the Shawaf PC (deploy/caddy/Caddyfile.local).
  static const secureProxyPort = 8443;

  /// True once the operator has installed the PC certificate and confirmed its
  /// fingerprint (see core/network/trust/local_ca.dart). Set by [load] at start and by
  /// the server-address dialog when a certificate is installed or removed.
  static bool caPinned = false;

  /// The explicit cleartext fallback. It defaults to on, so a site still running a
  /// plain-http server keeps working untouched; the operator turns it off in the
  /// server-address dialog once the PC serves HTTPS, and from then on the app refuses
  /// http addresses for non-loopback servers.
  static bool allowCleartext = true;

  static void setCaPinned(bool value) => caPinned = value;

  /// Turns what a person typed into a clean base URL, or returns null when it cannot
  /// be a server address under the current transport settings.
  static String? normalize(String input) => normalizeTransport(input,
      caPinned: caPinned, allowCleartext: allowCleartext);

  /// [normalize] with the transport settings passed in, so the rules are testable
  /// without platform storage:
  /// - a bare address with no port is the secure console: https on [secureProxyPort];
  /// - a bare address with a port is https once a PC certificate is pinned, or when
  ///   cleartext is off — otherwise the plain http it has always been;
  /// - an address typed with a scheme keeps it, except that http to a non-loopback
  ///   server is refused while cleartext is off.
  static String? normalizeTransport(String input,
      {required bool caPinned, required bool allowCleartext}) {
    var text = input.trim();
    if (text.isEmpty) return null;
    if (!text.contains('://')) {
      final hasPort = RegExp(r':\d+$').hasMatch(text.split('/').first);
      final https = !hasPort || caPinned || !allowCleartext;
      text = https ? 'https://$text' : 'http://$text';
      if (!hasPort) text = '$text:$secureProxyPort';
    }
    final uri = Uri.tryParse(text);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.fragment.isNotEmpty) {
      return null;
    }
    if (uri.path.isNotEmpty && uri.path != '/') return null;
    if (uri.scheme == 'http' && !allowCleartext && !_isLoopback(uri.host)) {
      return null;
    }
    final port = uri.hasPort ? ':${uri.port}' : '';
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return '${uri.scheme}://$host$port';
  }

  static bool _isLoopback(String host) =>
      host == 'localhost' || host == '127.0.0.1' || host == '::1';

  /// Loads the saved settings into memory and the saved address into [AppConfig].
  /// Call once before the app starts, after installLocalCaTrust: [caPinned] is
  /// whether that step found an installed PC certificate.
  static Future<void> load({bool caPinned = false}) async {
    ServerSettings.caPinned = caPinned;
    final prefs = await SharedPreferences.getInstance();
    allowCleartext = prefs.getBool(_allowCleartextKey) ?? true;
    final saved = prefs.getString(_key);
    if (saved != null) AppConfig.setServer(normalize(saved));
  }

  /// Saves and applies a new address. Returns false when it is not a valid address.
  static Future<bool> save(String input) async {
    final url = normalize(input);
    if (url == null) return false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, url);
    AppConfig.setServer(url);
    return true;
  }

  /// Persists the cleartext fallback choice from the server-address dialog.
  static Future<void> saveAllowCleartext(bool value) async {
    allowCleartext = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_allowCleartextKey, value);
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
    AppConfig.setServer(null);
  }
}
