import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

void main() {
  test('camera without a stored fps target shows "not set", never 15', () {
    final cam = Camera.fromJson(const {'id': 'c1', 'name': 'Gate', 'fps_target': null});
    expect(cam.fpsTarget, 0);
    expect(cam.fpsTargetLabel, 'not set');
  });

  test('stored fps target is shown as is', () {
    final cam = Camera.fromJson(const {'id': 'c1', 'name': 'Gate', 'fps_target': 12});
    expect(cam.fpsTargetLabel, '12');
  });
}
