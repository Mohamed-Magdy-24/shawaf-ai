import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SHAWAF AI - Correction Order 5 Production Mock Data Purge Guard', () {
    test('ai_analytics_page.dart must contain zero hard-coded metric literals or mock people', () {
      final file = File('lib/features/system/presentation/pages/ai_analytics_page.dart');
      expect(file.existsSync(), isTrue, reason: 'ai_analytics_page.dart must exist');

      final content = file.readAsStringSync();

      // Assert specific prohibited metric literals from Order 5
      final prohibitedLiterals = [
        "'total_today': 12",
        "'total_week': 48",
        "'total_month': 184",
        "98.4",
        "38.3",
        "26.7",
        "Ahmed Hassan",
        "Tariq Al-Mansoor",
        "Khaled Al-Ghamdi",
        "'uptime_percentage': 99.4",
        "'uptime_percentage': 98.7",
      ];

      for (final literal in prohibitedLiterals) {
        expect(
          content.contains(literal),
          isFalse,
          reason: 'Prohibited mock literal found in ai_analytics_page.dart: "$literal"',
        );
      }
    });

    test('overview_page.dart must contain zero hard-coded latency, incident age, or story text', () {
      final file = File('lib/features/overview/presentation/pages/overview_page.dart');
      expect(file.existsSync(), isTrue, reason: 'overview_page.dart must exist');

      final content = file.readAsStringSync();

      // Assert specific prohibited metric literals and story text from Order 5
      final prohibitedLiterals = [
        "3.6 ms",
        "3.6ms",
        "14m ago",
        "Ahmed Hassan",
        "EMP-1042",
        "Repeat Offender (4 in 7d)",
        "crane exclusion sweep radius",
        "98% AI confidence",
        "98%",
      ];

      for (final literal in prohibitedLiterals) {
        expect(
          content.contains(literal),
          isFalse,
          reason: 'Prohibited mock literal found in overview_page.dart: "$literal"',
        );
      }
    });

    test('mobile-app/lib tree contains zero occurrences of purged employee names or mock stories', () {
      final libDir = Directory('lib');
      final prohibitedPatterns = [
        RegExp(r'Ahmed Hassan'),
        RegExp(r'crane exclusion sweep'),
        RegExp(r'Repeat Offender \(4 in 7d\)'),
      ];

      final dartFiles = libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));

      for (final file in dartFiles) {
        final content = file.readAsStringSync();
        for (final pattern in prohibitedPatterns) {
          expect(
            pattern.hasMatch(content),
            isFalse,
            reason: 'File ${file.path} contains prohibited mock pattern: ${pattern.pattern}',
          );
        }
      }
    });
  });
}
