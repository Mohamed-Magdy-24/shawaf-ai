import 'dart:io';

Future<String> saveExportFile(String filename, List<int> bytes) async {
  try {
    String downloadsPath;
    if (Platform.isWindows) {
      final profile =
          Platform.environment['USERPROFILE'] ?? 'C:\\Users\\Default';
      downloadsPath = '$profile\\Downloads';
    } else if (Platform.isLinux || Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? '.';
      downloadsPath = '$home/Downloads';
    } else {
      downloadsPath = Directory.systemTemp.path;
    }
    final targetDir = Directory(downloadsPath);
    if (!targetDir.existsSync()) {
      targetDir.createSync(recursive: true);
    }
    final separator = Platform.isWindows ? '\\' : '/';
    final filePath = '$downloadsPath$separator$filename';
    final file = File(filePath);
    file.writeAsBytesSync(bytes);
    return file.path;
  } catch (_) {
    final tmpFile = File('${Directory.systemTemp.path}/$filename');
    tmpFile.writeAsBytesSync(bytes);
    return tmpFile.path;
  }
}
