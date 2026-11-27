import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/domain/report_buckets.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/ai_analytics_page.dart';

List<Map<String, dynamic>> _days(int n, int Function(int) f) {
  final end = DateTime(2026, 11, 25);
  return [for (var i = 0; i < n; i++) {'date': end.subtract(Duration(days: n - 1 - i)).toIso8601String().substring(0, 10), 'weekday': 'x', 'count': f(i)}];
}

void main() {
  test('weeks are 7-day blocks ending on the last day and sum their days', () {
    final b = bucketDays(_days(14, (i) => i == 3 ? 5 : 1), ReportGroup.week);
    expect(b.length, 2);
    expect(b[0].count, 11);
    expect(b[1].count, 7);
    expect(b[1].to, DateTime(2026, 11, 25));
  });

  test('months group by calendar month and days to ask for start at the first of the oldest month', () {
    expect(reportDaysFor(ReportGroup.month, 2, DateTime(2026, 11, 25)), 25 + 31);
    final b = bucketDays(_days(40, (i) => 1), ReportGroup.month);
    expect(b.length, 2);
    expect(b.fold<int>(0, (a, x) => a + x.count), 40);
  });

  test('empty buckets never rank as peak days', () {
    final b = bucketDays(_days(5, (i) => i == 2 ? 9 : 0), ReportGroup.day);
    expect(topBuckets(b), {2});
    expect(topBuckets(bucketDays(_days(5, (i) => 0), ReportGroup.day)), isEmpty);
  });

  testWidgets('page shows real totals, peak, comparison and the type table; empty period shows an honest empty state', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 3600));
    var empty = false;
    Future<Map<String, dynamic>> loader(String site, int days, String metric) async => {
          'timezone': 'Africa/Cairo',
          'days': _days(days, (i) => empty ? 0 : (i == days - 2 ? 8 : 1)),
          'change_pct': empty ? null : 50.0,
          'previous': {'from': 'a', 'to': 'b', 'total': empty ? 0 : 10},
          'top_days': empty ? [] : [{'date': '2026-11-24', 'weekday': 'Tue', 'count': 8, 'rank': 1}],
          'by_type': empty ? [] : [{'type': 'restricted_zone.entry.detected', 'count': 7, 'resolved': 2, 'last_at': '2026-11-24T10:00:00+02:00'}],
        };
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: AiAnalyticsPage(siteIdOverride: 's1', loader: loader, zoneLoader: (_, __) async => {'zones': []}, hoursLoader: (_, __) async => {'hours': []}, shiftsLoader: (_, __) async => {'shifts': []}, heatLoader: (_, __, ___) async => {'cells': []}, camerasLoader: (_) async => [], gateLoader: (_, __) async => {'cameras': [], 'shifts': []}, responseLoader: (_, __) async => {'total': 0}, safetyRulesLoader: (_) async => {'rules': []}, safetySignalsLoader: (_) async => {'signals': []}))));
    await tester.pumpAndSettle();
    expect(find.text('Reports'), findsOneWidget);
    expect(find.text('Peak week'), findsOneWidget);
    expect(find.textContaining('↑ 50%'), findsOneWidget);
    expect(find.text('restricted zone entry detected'), findsOneWidget);
    expect(find.byKey(const Key('top-day-2026-11-24')), findsOneWidget);
    expect(find.byKey(const Key('export-csv')), findsOneWidget);
    expect(tester.takeException(), isNull);

    empty = true;
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No open violations in this period.'), findsOneWidget);
    expect(find.text('Nothing recorded in this period.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow phone width does not overflow', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 900));
    Future<Map<String, dynamic>> loader(String site, int days, String metric) async => {
          'timezone': 'Africa/Cairo', 'days': _days(days, (i) => i % 3), 'change_pct': -12.0, 'previous': {'total': 5}, 'top_days': [], 'by_type': [{'type': 'ppe.missing', 'count': 3, 'resolved': 1, 'last_at': null}],
        };
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: AiAnalyticsPage(siteIdOverride: 's1', loader: loader, zoneLoader: (_, __) async => {'zones': []}, hoursLoader: (_, __) async => {'hours': []}, shiftsLoader: (_, __) async => {'shifts': []}, heatLoader: (_, __, ___) async => {'cells': []}, camerasLoader: (_) async => [], gateLoader: (_, __) async => {'cameras': [], 'shifts': []}, responseLoader: (_, __) async => {'total': 0}, safetyRulesLoader: (_) async => {'rules': []}, safetySignalsLoader: (_) async => {'signals': []}))));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('jump chips list every new section and opening with a section scrolls to it', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 800));
    Future<Map<String, dynamic>> loader(String site, int days, String metric) async => {'timezone': 'Africa/Cairo', 'days': _days(days, (i) => 0), 'change_pct': null, 'previous': {'total': 0}, 'top_days': [], 'by_type': []};
    Widget page(String? section) => MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: AiAnalyticsPage(siteIdOverride: 's1', initialSection: section, loader: loader, zoneLoader: (_, __) async => {'zones': []}, hoursLoader: (_, __) async => {'hours': []}, shiftsLoader: (_, __) async => {'shifts': []}, heatLoader: (_, __, ___) async => {'cells': []}, camerasLoader: (_) async => [], gateLoader: (_, __) async => {'cameras': [], 'shifts': []}, responseLoader: (_, __) async => {'total': 0}, safetyRulesLoader: (_) async => {'rules': []}, safetySignalsLoader: (_) async => {'signals': []})));
    await tester.pumpWidget(page(null));
    await tester.pumpAndSettle();
    for (final k in reportSections.keys) {
      expect(find.byKey(Key('jump-$k')), findsOneWidget);
    }
    await tester.tap(find.byKey(const Key('jump-safety')));
    await tester.pumpAndSettle();
    final chip = find.byKey(const Key('jump-safety'));
    expect(chip.evaluate().isEmpty || tester.getTopLeft(chip).dy < 0, isTrue, reason: 'the chip row scrolled out of view, so the page moved down to the card');
    await tester.pumpWidget(page('safety'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
