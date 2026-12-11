import 'export_stub.dart'
    if (dart.library.io) 'export_io.dart'
    if (dart.library.html) 'export_web.dart' as export_file;

/// Saves [bytes] as a file named [filename] using only the implementation
/// supported by this platform, and returns where the file went (on web, a
/// confirmation string — the browser owns the actual download).
///
/// This is the platform save helper the legacy transport
/// delegated to, relocated from the legacy services layer so the export
/// downloads that outlived the legacy service (violation snapshots and
/// clips, report exports) keep working unchanged.
Future<String> saveExportFile(String filename, List<int> bytes) =>
    export_file.saveExportFile(filename, bytes);
