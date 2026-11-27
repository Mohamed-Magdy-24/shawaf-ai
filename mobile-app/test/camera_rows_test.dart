import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/camera_rows.dart';

void main() {
  test('a list, as the API client returns it, gives the cameras', () {
    final rows = cameraRows([
      {'camera_id': 'a'},
      'junk',
      {'camera_id': 'b'}
    ]);
    expect(rows.map((c) => c['camera_id']), ['a', 'b']);
  });

  test('a whole object with a cameras key also works', () {
    expect(
        cameraRows({
          'cameras': [
            {'camera_id': 'a'}
          ]
        }).length,
        1);
  });

  test('anything else is an empty list', () {
    expect(cameraRows(null), isEmpty);
    expect(cameraRows('x'), isEmpty);
    expect(cameraRows({'cameras': 3}), isEmpty);
  });
}
