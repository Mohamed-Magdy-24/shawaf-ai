import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/cameras/domain/vendor_stream_path.dart';

void main() {
  test('nothing is built until brand, channel and stream are all chosen', () {
    expect(vendorStreamPath(null, 1, 'main'), isNull);
    expect(vendorStreamPath('Dahua', null, 'main'), isNull);
    expect(vendorStreamPath('Dahua', 1, null), isNull);
    expect(vendorStreamPath('Dahua', 0, 'main'), isNull);
    expect(vendorStreamPath('Custom / Other', 1, 'main'), isNull);
  });
  test('Dahua and Hikvision paths', () {
    expect(vendorStreamPath('Dahua', 1, 'main'), '/cam/realmonitor?channel=1&subtype=0');
    expect(vendorStreamPath('Dahua', 1, 'sub'), '/cam/realmonitor?channel=1&subtype=1');
    expect(vendorStreamPath('Dahua', 3, 'sub'), '/cam/realmonitor?channel=3&subtype=1');
    expect(vendorStreamPath('Hikvision', 1, 'main'), '/Streaming/Channels/101');
    expect(vendorStreamPath('Hikvision', 1, 'sub'), '/Streaming/Channels/102');
    expect(vendorStreamPath('Hikvision', 2, 'sub'), '/Streaming/Channels/202');
    expect(vendorStreamPath('Hikvision', 33, 'main'), '/Streaming/Channels/3301');
    expect(vendorStreamPath('Hikvision', 33, 'sub'), '/Streaming/Channels/3302');
    expect(vendorStreamPath('Hikvision', 64, 'sub'), '/Streaming/Channels/6402');
  });
}
