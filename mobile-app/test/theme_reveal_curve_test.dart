import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_effects.dart';

void main() {
  // Radius progress measured on the reference video, 60 fps, one sample per 17 ms of a 170 ms reveal.
  final measured = <double, double>{
    0.1: 0.10, 0.2: 0.15, 0.3: 0.20, 0.4: 0.27, 0.5: 0.39,
    0.6: 0.48, 0.7: 0.64, 0.8: 0.78, 0.9: 0.93, 1.0: 1.0,
  };
  test('theme reveal easing matches the measured reference within 0.05', () {
    measured.forEach((t, p) {
      expect(AppMotion.themeRevealCurve.transform(t), closeTo(p, 0.05), reason: 't=$t');
    });
    expect(AppMotion.themeReveal.inMilliseconds, 170);
  });
}
