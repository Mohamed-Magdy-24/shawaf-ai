import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/services/api_service.dart';

void main() {
 test('native export persists the exact downloaded bytes', () async {
  final filename='shawaf-export-test-${DateTime.now().microsecondsSinceEpoch}.csv';
  final bytes=[105,100,44,115,116,97,116,117,115,10];
  final path=await ApiService().saveExportFile(filename,bytes);
  final file=File(path);
  try {expect(await file.readAsBytes(),bytes);} finally {await file.delete();}
 });
}
