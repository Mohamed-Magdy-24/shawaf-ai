import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'ca_fingerprint.dart';

/// The Shawaf PC makes its own certificate authority (certs/ca.crt, see
/// deploy/windows/enable-server-tls.ps1). Android and the Dart network stack do not
/// trust a certificate authority that was only installed in the phone's settings, so
/// the app keeps its own copy of the one the user picks.
///
/// Trust is pinned, not broad: installing a certificate here requires the user to
/// confirm its SHA-256 fingerprint against the one the PC prints, and once installed
/// the authority is the ONLY root the app's connections trust (withTrustedRoots:
/// false). Every connection this app makes goes to the one Shawaf server, so nothing
/// else needs the system list — and a certificate from any other authority, including
/// one installed phone-wide, stops working for this server. The file is public (it
/// holds no private key).
const _prefKey = 'server_ca_pem';
const _fingerprintKey = 'server_ca_fingerprint';
SecurityContext? _context;
String? _fingerprint;

class _CaOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(_context ?? context);
    // Never click through a failed check: a certificate that does not chain to the
    // pinned authority is refused outright.
    client.badCertificateCallback = (cert, host, port) => false;
    return client;
  }
}

SecurityContext? _build(String pem) {
  try {
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.setTrustedCertificatesBytes(utf8.encode(pem));
    return ctx;
  } on TlsException {
    return null;
  }
}

/// Call once at start. Loads the saved authority, if any, and applies it to every connection.
Future<void> installLocalCaTrust() async {
  final prefs = await SharedPreferences.getInstance();
  final saved = prefs.getString(_prefKey);
  if (saved != null) {
    _context = _build(saved);
    if (_context != null) {
      // The fingerprint is derived from the stored certificate itself, so an install
      // made before fingerprint pinning existed gains one with no operator action.
      _fingerprint = caFingerprintOfPem(saved);
      if (_fingerprint != null) {
        await prefs.setString(_fingerprintKey, _fingerprint!);
      }
    }
  }
  HttpOverrides.global = _CaOverrides();
}

bool get localCaTrusted => _context != null;

/// The SHA-256 fingerprint of the installed authority, in the PC's display form.
String? get localCaFingerprint => _fingerprint;

/// The fingerprint a PEM file WOULD have, computed without trusting anything. The
/// server-address dialog shows this and asks the user to confirm it before calling
/// [trustCaPem].
String? caFingerprintOf(String pem) => caFingerprintOfPem(pem);

/// Saves and applies a certificate authority in PEM form, but only when its
/// fingerprint equals [confirmedFingerprint] — the value the user just compared
/// against the PC. Returns null on success, or a short reason.
Future<String?> trustCaPem(String pem,
    {required String confirmedFingerprint}) async {
  if (!pem.contains('BEGIN CERTIFICATE')) {
    return 'That file is not a certificate (.crt in PEM form).';
  }
  final fingerprint = caFingerprintOfPem(pem);
  if (fingerprint == null) {
    return 'That file could not be read as a certificate.';
  }
  if (fingerprint != confirmedFingerprint) {
    return 'That certificate does not match the fingerprint you confirmed.';
  }
  final ctx = _build(pem);
  if (ctx == null) return 'That file could not be read as a certificate.';
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_prefKey, pem);
  await prefs.setString(_fingerprintKey, fingerprint);
  _context = ctx;
  _fingerprint = fingerprint;
  HttpOverrides.global = _CaOverrides();
  return null;
}

Future<void> forgetLocalCa() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove(_prefKey);
  await prefs.remove(_fingerprintKey);
  _context = null;
  _fingerprint = null;
}
