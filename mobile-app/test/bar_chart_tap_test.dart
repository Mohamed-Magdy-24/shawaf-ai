import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/core/ui/charts.dart';

void main() {
  testWidgets('clicking a bar reports its index; each bar is a labelled button', (tester) async {
    final handle = tester.ensureSemantics();
    int? tapped;
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: Center(child: SizedBox(width: 600, child: BarChartWidget(values: const [1, 5, 3], labels: const ['a', 'b', 'c'], onTap: (i) => tapped = i))))));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('b: 5'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('c: 3'));
    expect(tapped, 2);
    handle.dispose();
  });
}
