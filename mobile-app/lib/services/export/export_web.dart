// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter
import 'dart:html' as html;
import 'dart:typed_data';

Future<String> saveExportFile(String filename, List<int> bytes) async {
  final mime = filename.endsWith('.xlsx')
      ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
      : filename.endsWith('.jpg')
          ? 'image/jpeg'
          : filename.endsWith('.png')
              ? 'image/png'
              : filename.endsWith('.mp4')
                  ? 'video/mp4'
                  : 'text/csv;charset=utf-8';
  final blob = html.Blob([Uint8List.fromList(bytes)], mime);
  final url = html.Url.createObjectUrlFromBlob(blob);
  final anchor = html.AnchorElement(href: url)..download = filename;
  html.document.body!.append(anchor);
  anchor.click();
  anchor.remove();
  // Let the browser start consuming the blob before releasing it.
  Future<void>.delayed(
      const Duration(seconds: 30), () => html.Url.revokeObjectUrl(url));
  return 'Browser download requested: $filename';
}
