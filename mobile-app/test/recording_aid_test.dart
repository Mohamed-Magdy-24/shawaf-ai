import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/config/app_config.dart';

void main() {
  test('the product build has no recording aids', () {
    expect(AppConfig.recordingBuild, isFalse);
    expect(AppConfig.themeRevealOverride, isNull);
  });
}
