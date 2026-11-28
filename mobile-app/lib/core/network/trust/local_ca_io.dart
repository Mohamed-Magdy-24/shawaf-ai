import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// The Shawaf PC makes its own certificate authority (deploy/shawaf-local-root.crt). Android and
/// the Dart network stack do not trust a certificate authority that was only installed in the phone's
/// settings, so the app keeps its own copy of the one the user picks and trusts only that, in
/// addition to the normal system list. The file is public (it holds no private key).
const _prefKey = 'server_ca_pem';
SecurityContext? _context;

class _CaOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(_context ?? context);
}

SecurityContext? _build(String pem) {
  try {
    final ctx = SecurityContext(withTrustedRoots: true);
    ctx.setTrustedCertificatesBytes(utf8.encode(pem));
    return ctx;
  } on TlsException {
    return null;
  }
}

/// Call once at start. Loads the saved authority, if any, and applies it to every connection.
Future<void> installLocalCaTrust() async {
  final saved = (await SharedPreferences.getInstance()).getString(_prefKey);
  if (saved != null) _context = _build(saved);
  HttpOverrides.global = _CaOverrides();
}

bool get localCaTrusted => _context != null;

/// Saves and applies a certificate authority in PEM form. Returns null on success, or a short reason.
Future<String?> trustCaPem(String pem) async {
  if (!pem.contains('BEGIN CERTIFICATE')) return 'That file is not a certificate (.crt in PEM form).';
  final ctx = _build(pem);
  if (ctx == null) return 'That file could not be read as a certificate.';
  await (await SharedPreferences.getInstance()).setString(_prefKey, pem);
  _context = ctx;
  HttpOverrides.global = _CaOverrides();
  return null;
}

Future<void> forgetLocalCa() async {
  await (await SharedPreferences.getInstance()).remove(_prefKey);
  _context = null;
}
