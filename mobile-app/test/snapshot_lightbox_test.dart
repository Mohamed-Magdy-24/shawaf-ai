import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/ui/app_dialog.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/alert_detail_page.dart';

// 1x1 PNG
final _png = Uint8List.fromList(base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='));

void main() {
  testWidgets('lightbox opens, offers download and closes with Esc', (tester) async {
    var downloads = 0;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showAppDialog<void>(
              context: context,
              builder: (_) => SnapshotLightbox(bytes: _png, onDownload: () async => downloads++),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('lightbox-close')), findsOneWidget);
    await tester.tap(find.byKey(const Key('lightbox-download')));
    await tester.pump();
    expect(downloads, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('lightbox-close')), findsNothing);
  });
}
