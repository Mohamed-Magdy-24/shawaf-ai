import 'package:shared_preferences/shared_preferences.dart';

/// "Remember me": the username, role and checkbox are kept on this device only when the person
/// ticks the box. The password is never stored. The single-use refresh token (7 days, rotated at
/// every use, revoked by the server on sign out) is kept so the next visit signs in without typing.
/// Every call is safe to fail: no storage simply means no remembering.
class RememberedLogin {
  static const _kRemember = 'shawaf_remember_me';
  static const _kUser = 'shawaf_remember_user';
  static const _kRole = 'shawaf_remember_role';
  static const _kRefresh = 'shawaf_remember_refresh';

  static Future<SharedPreferences?> _p() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  static Future<bool> isOn() async => (await _p())?.getBool(_kRemember) ?? false;
  static Future<String> username() async => (await _p())?.getString(_kUser) ?? '';
  static Future<String> role() async => (await _p())?.getString(_kRole) ?? '';
  static Future<String?> refreshToken() async => (await _p())?.getString(_kRefresh);

  static Future<void> setOn(bool on) async {
    final p = await _p();
    if (p == null) return;
    await p.setBool(_kRemember, on);
    if (!on) {
      await p.remove(_kUser);
      await p.remove(_kRole);
      await p.remove(_kRefresh);
    }
  }

  static Future<void> saveIdentity(String user, String role) async {
    final p = await _p();
    if (p == null || !(p.getBool(_kRemember) ?? false)) return;
    await p.setString(_kUser, user);
    await p.setString(_kRole, role);
  }

  /// Only keeps the token while the box is ticked.
  static Future<void> saveRefresh(String? token) async {
    final p = await _p();
    if (p == null || !(p.getBool(_kRemember) ?? false)) return;
    if (token == null || token.isEmpty) {
      await p.remove(_kRefresh);
    } else {
      await p.setString(_kRefresh, token);
    }
  }

  /// Sign out: the session goes, the username stays for the next sign in.
  static Future<void> clearSession() async {
    final p = await _p();
    if (p == null) return;
    await p.remove(_kRefresh);
    await p.remove(_kRole);
  }
}
