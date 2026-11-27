import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/ai_analytics_page.dart';

List<Map<String, dynamic>> _days(int n) {
  final end = DateTime(2026, 11, 25);
  return [for (var i = 0; i < n; i++) {'date': end.subtract(Duration(days: n - 1 - i)).toIso8601String().substring(0, 10), 'weekday': 'x', 'count': i % 4}];
}

/// Reports page must lay out without overflow on very small phones, foldables,
/// tablets and desktop, at default and enlarged system text.
void main() {
  const sizes = <String, Size>{
    'tiny 320x568': Size(320, 568),
    'compact 360x640': Size(360, 640),
    'tall 412x915': Size(412, 915),
    'foldable 600x960': Size(600, 960),
    'tablet 820x1180': Size(820, 1180),
    'landscape 915x412': Size(915, 412),
    'desktop 1920x1080': Size(1920, 1080),
  };
  for (final scale in [1.0, 1.5, 2.0]) {
    for (final e in sizes.entries) {
      testWidgets('reports page, ${e.key}, text x$scale: no overflow, empty and filled', (tester) async {
        await tester.binding.setSurfaceSize(e.value);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        for (final filled in [true, false]) {
          Future<Map<String, dynamic>> loader(String site, int days, String metric) async => {
                'timezone': 'Africa/Cairo',
                'days': _days(days),
                'change_pct': filled ? -12.0 : null,
                'previous': {'total': filled ? 5 : 0},
                'top_days': [],
                'by_type': filled ? [{'type': 'restricted_zone.entry.detected', 'count': 3, 'resolved': 1, 'last_at': null}] : [],
              };
          await tester.pumpWidget(MediaQuery(
            data: MediaQueryData(size: e.value, textScaler: TextScaler.linear(scale)),
            child: MaterialApp(
                theme: AppTheme.darkTheme,
                home: Scaffold(
                    body: AiAnalyticsPage(
                        siteIdOverride: 's1',
                        loader: loader,
                        zoneLoader: (_, __) async => {'zones': []},
                        hoursLoader: (_, __) async => {'hours': []},
                        shiftsLoader: (_, __) async => {'shifts': []},
                        heatLoader: (_, __, ___) async => {'cells': []},
                        camerasLoader: (_) async => [],
                        gateLoader: (_, __) async => {'cameras': [], 'shifts': []},
                        responseLoader: (_, __) async => {'total': 0},
                        safetyRulesLoader: (_) async => {'rules': []},
                        safetySignalsLoader: (_) async => {'signals': []}))),
          ));
          await tester.pumpAndSettle();
          expect(find.text('Reports'), findsOneWidget);
          expect(tester.takeException(), isNull, reason: '${e.key} x$scale filled=$filled');
        }
      });
    }
  }
}
