import 'dart:ui' show Offset;
import '../entities/system_snapshots.dart';

/// Every read and write behind the Settings page and its cards: the
/// accounts list, the identity, retention and shifts settings, the
/// safety rules and signals, and the keep-clear areas. All of it goes
/// through `IApiClient`; no page or card talks to the client directly.
abstract class ISettingsRepository {
  /// The accounts on this server (the settings page's accounts tab).
  Future<AccountsSnapshot> getAccounts();

  /// One account change (create, reset, disable or delete), as the
  /// settings page's dialog builds it. The server is the authority and
  /// checks the caller's rights again.
  Future<void> accountAction(Map<String, dynamic> body);

  /// The identity settings of one site (face matching and cross-camera
  /// linking switches and their times), as the server returns them.
  Future<Map<String, dynamic>> getIdentitySettings(String siteId);

  /// Saves identity settings and returns the server's updated document.
  Future<Map<String, dynamic>> saveIdentitySettings(
      String siteId, Map<String, dynamic> body);

  /// How long one site keeps violation evidence, and the server's limit.
  Future<Map<String, dynamic>> getRetention(String siteId);

  /// Saves how long one site keeps violation evidence (0 keeps
  /// everything until the IT admin cleans it by hand).
  Future<void> saveRetention(String siteId, int evidenceDays);

  /// The work shifts of one site, as the server returns them.
  Future<Map<String, dynamic>> getShifts(String siteId);

  /// Saves the work shifts of one site and returns the server's updated
  /// document. [rows] are the editor's rows (name, start, end); the
  /// saved body trims the names, exactly as the card built it before.
  Future<Map<String, dynamic>> saveShifts(
      String siteId, List<Map<String, String>> rows);

  /// The safety rules of one site: what is switched on and how far each
  /// rule can be trusted.
  Future<Map<String, dynamic>> getSafetyRules(String siteId);

  /// The signals one site's cameras raised for a person to confirm.
  Future<Map<String, dynamic>> getSafetySignals(String siteId);

  /// Switches one safety rule on or off.
  Future<void> setSafetyRule(String siteId, String rule, bool enabled);

  /// Records a person's answer (confirmed or dismissed) to one signal.
  Future<void> reviewSafetySignal(
      String siteId, String signalId, String status);

  /// The site's cameras, as rows (camera_id, name, ...).
  Future<List<Map<String, dynamic>>> getCameras(String siteId);

  /// One camera's keep-clear area (its corners), or null when the
  /// camera has none.
  Future<List<Offset>?> getKeepClearArea(String siteId, String cameraId);

  /// Saves one camera's keep-clear area; a null area clears it.
  Future<void> saveKeepClearArea(
      String siteId, String cameraId, List<Offset>? area);
}
