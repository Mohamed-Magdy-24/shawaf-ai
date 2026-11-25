import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/ai_analytics_page.dart';

// Opt-in evidence, fed only by a real database integration test response.
void main() {
  final dir = Platform.environment['SHAWAF_EVIDENCE_DIR'];
  testWidgets('render actual analytics handler response without test HTTP override', (tester) async {
    final icons=FontLoader('MaterialIcons');
    icons.addFont(Future.value(ByteData.sublistView(File('${Platform.environment['FLUTTER_ROOT'] ?? '/tmp/flutter'}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf').readAsBytesSync())));
    await icons.load();
    final data = jsonDecode(File('$dir/analytics.json').readAsStringSync()) as Map<String, dynamic>;
    for (final name in ['Inter', 'Roboto', 'JetBrains Mono']) {
      final loader = FontLoader(name);
      loader.addFont(Future.value(ByteData.sublistView(File('test/assets/fonts/Inter-Regular.ttf').readAsBytesSync())));
      await loader.load();
    }
    tester.view.physicalSize = const Size(1366,768);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.binding.setSurfaceSize(const Size(1366,768));
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(theme: AppTheme.darkTheme, home: RepaintBoundary(key: key, child: AiAnalyticsPage(initialData: data))));
    await tester.pumpAndSettle();
    expect(find.text('Violations over time'), findsOneWidget);
    expect(find.text('Failed to load analytics dashboard'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final boundary=key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image=await boundary.toImage();
      final png=await image.toByteData(format: ui.ImageByteFormat.png);
      File('$dir/analytics.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }, skip: dir == null);
}
