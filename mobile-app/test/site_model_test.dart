import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

void main() {
  test('a site without a timezone keeps it empty instead of inventing UTC', () {
    final s = Site.fromJson(const {'id': 'a', 'code': 'X', 'name': 'X'});
    expect(s.timezone, '');
  });
  test('a reported timezone is kept as sent', () {
    final s = Site.fromJson(const {'id': 'a', 'code': 'X', 'name': 'X', 'timezone': 'Africa/Cairo'});
    expect(s.timezone, 'Africa/Cairo');
  });
}
