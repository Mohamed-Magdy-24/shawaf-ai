import 'package:shared_preferences/shared_preferences.dart';

import 'app_config.dart';

/// The address of the Shawaf server this app talks to, chosen by the user at runtime.
/// It is not a secret, so it lives in ordinary preferences. Nothing is hard-coded for it.
class ServerSettings {
  const ServerSettings._();

  static const _key = 'server_base_url';

  /// The port of the secure console and API on the Shawaf PC (deploy/caddy/Caddyfile.local).
  static const secureProxyPort = 8443;

  /// Turns what a person typed into a clean base URL like http://192.168.1.20:8080,
  /// or returns null when it cannot be a server address.
  static String? normalize(String input) {
    var text = input.trim();
    if (text.isEmpty) return null;
    if (!text.contains('://')) {
      // A bare address with a port keeps the plain http it always had (192.168.1.20:8080).
      // A bare address with no port means the secure console the PC serves (see HTTPS_AND_PHONE.md).
      final hasPort = RegExp(r':\d+$').hasMatch(text.split('/').first);
      text = hasPort ? 'http://$text' : 'https://$text:$secureProxyPort';
    }
    final uri = Uri.tryParse(text);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.fragment.isNotEmpty) {
      return null;
    }
    if (uri.path.isNotEmpty && uri.path != '/') return null;
    final port = uri.hasPort ? ':${uri.port}' : '';
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return '${uri.scheme}://$host$port';
  }

  /// Loads a saved address, if any, into [AppConfig]. Call once before the app starts.
  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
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

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
    AppConfig.setServer(null);
  }
}
