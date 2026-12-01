import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/cameras/domain/zone_rule.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/safety_zones_page.dart';

void main() {
  test('rule round trips through the backend shape', () {
    final r = ZoneRule.fromJson({'name': 'Press', 'rule_mode': 'AUTHORIZED_ONLY', 'rule_label': 'Entered press', 'days': [0, 4], 'from': '08:00', 'to': '17:00'});
    expect(r.mode, ZoneRule.authorizedOnly);
    expect(r.days, {0, 4});
    expect(r.isValid, isTrue);
    expect(r.summary, 'Only authorized staff allowed · 08:00 to 17:00 · Mon, Fri');
    expect(r.toJson()['from'], '08:00');
    expect(ZoneRule.fromJson(r.toJson().map((k, v) => MapEntry(k, v))).name, 'Press');
  });

  test('a rule needs a name, a day and a consistent time range', () {
    expect(const ZoneRule(name: ' ').isValid, isFalse);
    expect(const ZoneRule(name: 'A', days: {}).isValid, isFalse);
    expect(const ZoneRule(name: 'A', from: '08:00').isValid, isFalse);
    expect(const ZoneRule(name: 'A', from: '08:00', to: '08:00').isValid, isFalse);
    expect(const ZoneRule(name: 'A').isValid, isTrue);
    expect(const ZoneRule(name: 'A').summary, 'Nobody allowed · all day · every day');
  });

  test('a malformed zone entry never throws, it is skipped', () {
    expect(SavedZone.tryParse('x'), isNull);
    expect(SavedZone.tryParse({'name': 'no camera'}), isNull);
    final z = SavedZone.tryParse({'id': 'z', 'camera_id': 'c1', 'camera_name': '', 'name': 'Dock', 'polygon': 'garbage'});
    expect(z!.cameraName, 'c1');
    expect(z.rule.name, 'Dock');
    expect(ZoneRule.fromJson(null).name, '');
  });

  test('an allowlist travels with an authorized-only zone and is dropped from a forbidden one', () {
    final r = ZoneRule.fromJson({'name': 'Press', 'rule_mode': 'AUTHORIZED_ONLY', 'allowed_departments': ['Maintenance', ' ', 'Press']});
    expect(r.departments, ['Maintenance', 'Press']);
    expect(r.summary, startsWith('Only Maintenance, Press allowed'));
    expect(r.toJson()['allowed_departments'], ['Maintenance', 'Press']);
    expect(r.copyWith(mode: ZoneRule.forbidden).toJson()['allowed_departments'], isEmpty);
  });
}
