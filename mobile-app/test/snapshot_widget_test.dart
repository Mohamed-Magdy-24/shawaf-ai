import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/alert_detail_page.dart';
import 'cubits_test.dart';
void main(){testWidgets('missing snapshot shows honest empty state, no drawn detection',(tester)async{
 final key=GlobalKey();
 await tester.pumpWidget(MaterialApp(home:RepaintBoundary(key:key,child:Scaffold(body:ViolationSnapshot(event:FakeSurveillanceRepository().testAlerts.first)))));
 await tester.pumpAndSettle();
 await tester.runAsync(()async{final image=await (key.currentContext!.findRenderObject() as RenderRepaintBoundary).toImage();final bytes=await image.toByteData(format:ui.ImageByteFormat.png);File('/tmp/snapshot-empty.png').writeAsBytesSync(bytes!.buffer.asUint8List());});
 expect(find.text('No snapshot available for this violation'),findsOneWidget);
 expect(find.textContaining('Bounding Box Detected'),findsNothing);
});}
