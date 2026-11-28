/// The web console runs in a browser, which keeps its own list of trusted certificates.
/// These functions do nothing there.
Future<void> installLocalCaTrust() async {}

bool get localCaTrusted => false;

/// Returns null on success, or a short reason.
Future<String?> trustCaPem(String pem) async => 'Certificates are managed by the browser.';

Future<void> forgetLocalCa() async {}
