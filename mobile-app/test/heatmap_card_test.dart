import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/heatmap_card.dart';

void main() {
  test('levels scale to the busiest cell and ignore cells outside the grid',
      () {
    final g = heatLevels({
      'grid_w': 4,
      'grid_h': 2,
      'peak_hits': 10,
      'cells': [
        {'x': 0, 'y': 0, 'hits': 10},
        {'x': 3, 'y': 1, 'hits': 5},
        {'x': 9, 'y': 9, 'hits': 99},
        {'x': -1, 'y': 0, 'hits': 4}
      ]
    });
    expect(g.length, 2);
    expect(g[0][0], 1.0);
    expect(g[1][3], 0.5);
    expect(g[0][1], 0.0);
    expect(
        heatLevels({'grid_w': 2, 'grid_h': 2, 'peak_hits': 0, 'cells': []})
            .expand((e) => e)
            .every((v) => v == 0),
        isTrue);
  });

  testWidgets(
      'heatmap card: no camera, empty, drawn grid, camera switch, error with retry',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    var cams = <Map<String, dynamic>>[];
    var mode = 'data';
    final asked = <String>[];
    Future<List<Map<String, dynamic>>> camLoader(String s) async => cams;
    Future<Map<String, dynamic>> loader(String s, String c, int d) async {
      asked.add('$c/$d');
      if (mode == 'error') throw Exception('x');
      return {
        'grid_w': 32,
        'grid_h': 18,
        'total_hits': mode == 'empty' ? 0 : 14,
        'peak_hits': 9,
        'cells': mode == 'empty'
            ? []
            : [
                {'x': 3, 'y': 4, 'hits': 9}
              ]
      };
    }

    Future<void> show() async {
      await tester.pumpWidget(MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
              body: SingleChildScrollView(
                  child: HeatmapCard(
                      key: UniqueKey(),
                      siteId: 's1',
                      loader: loader,
                      camerasLoader: camLoader)))));
      await tester.pumpAndSettle();
    }

    await show();
    expect(find.byKey(const ValueKey('heat-no-camera')), findsOneWidget);
    cams = [
      {'camera_id': 'c1', 'name': 'Press'},
      {'camera_id': 'c2', 'name': 'Pack'}
    ];
    await show();
    expect(find.byKey(const ValueKey('heat-grid')), findsOneWidget);
    expect(asked.last, 'c1/7');
    await tester.tap(find.byKey(const ValueKey('heat-days-30')));
    await tester.pumpAndSettle();
    expect(asked.last, 'c1/30');
    mode = 'empty';
    await tester.tap(find.byKey(const ValueKey('heat-days-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('heat-empty')), findsOneWidget);
    mode = 'error';
    await tester.tap(find.byKey(const ValueKey('heat-days-7')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('heat-retry')), findsOneWidget);
  });
}
