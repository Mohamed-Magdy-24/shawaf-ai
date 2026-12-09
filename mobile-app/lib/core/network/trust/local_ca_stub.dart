/// The web console runs in a browser, which keeps its own list of trusted certificates.
/// These functions do nothing there.
Future<void> installLocalCaTrust() async {}

bool get localCaTrusted => false;

/// The web build never pins a certificate itself; the browser owns trust.
String? get localCaFingerprint => null;

/// Returns null on web: there is no file to fingerprint outside a browser picker flow,
/// and the browser would manage its trust anyway.
String? caFingerprintOf(String pem) => null;

/// Returns null on success, or a short reason.
Future<String?> trustCaPem(String pem,
        {required String confirmedFingerprint}) async =>
    'Certificates are managed by the browser.';

Future<void> forgetLocalCa() async {}
