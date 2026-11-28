import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/ui/load_gate.dart';

void main() {
  Widget host(bool ready, {required VoidCallback onBuild}) => MaterialApp(
      home: Scaffold(
          body: LoadGate(
              ready: ready,
              child: Builder(builder: (_) {
                onBuild();
                return const Text('content');
              }))));

  testWidgets('content is not built while loading and a fast load shows no spinner', (t) async {
    var built = 0;
    await t.pumpWidget(host(false, onBuild: () => built++));
    expect(built, 0);
    expect(find.text('content'), findsNothing);
    await t.pumpWidget(host(true, onBuild: () => built++));
    await t.pumpAndSettle();
    expect(find.text('content'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('a slow load fades in a progress ring, then the content replaces it', (t) async {
    await t.pumpWidget(host(false, onBuild: () {}));
    await t.pump(const Duration(milliseconds: 300));
    final opacity = t.widget<AnimatedOpacity>(find.byType(AnimatedOpacity));
    expect(opacity.opacity, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await t.pumpWidget(host(true, onBuild: () {}));
    await t.pumpAndSettle();
    expect(find.text('content'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
