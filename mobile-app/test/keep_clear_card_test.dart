import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/keep_clear_card.dart';

void main() {
  test('parse keeps only a real polygon', () {
    expect(parseKeepClear(null), isNull);
    expect(
        parseKeepClear([
          [0.1, 0.1],
          [0.5, 0.1]
        ]),
        isNull);
    expect(
        parseKeepClear([
          [0.1, 0.1],
          [0.5, 0.1],
          [0.5, 0.6]
        ]),
        hasLength(3));
  });

  testWidgets('tap three corners, save sends them, clear sends null',
      (t) async {
    List<Offset>? saved;
    var calls = 0;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: KeepClearCard(
      siteId: 's',
      camerasLoader: (s) async => [
        {'camera_id': 'c1', 'name': 'Door'}
      ],
      areaLoader: (s, c) async => null,
      areaSaver: (s, c, a) async {
        calls++;
        saved = a;
      },
    )))));
    await t.pumpAndSettle();
    FilledButton save() =>
        t.widget<FilledButton>(find.byKey(const ValueKey('keepclear-save')));
    expect(save().onPressed, isNull);
    final canvas = find.byKey(const ValueKey('keepclear-canvas'));
    final tl = t.getTopLeft(canvas), sz = t.getSize(canvas);
    for (final f in [
      const Offset(.2, .2),
      const Offset(.7, .2),
      const Offset(.7, .7)
    ]) {
      await t.tapAt(tl + Offset(sz.width * f.dx, sz.height * f.dy));
      await t.pump();
    }
    expect(save().onPressed, isNotNull);
    await t.tap(find.byKey(const ValueKey('keepclear-save')));
    await t.pumpAndSettle();
    expect(saved, hasLength(3));
    expect(saved![1].dx, closeTo(.7, .02));
    await t.tap(find.byKey(const ValueKey('keepclear-clear')));
    await t.pumpAndSettle();
    expect(saved, isNull);
    expect(calls, 2);
  });

  testWidgets('no camera shows the designed empty state', (t) async {
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: KeepClearCard(siteId: 's', camerasLoader: (s) async => []))));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('keepclear-no-camera')), findsOneWidget);
  });
}
