import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/cameras/domain/onvif_discovery.dart';

void main() {
  test('reads the brand, device and streams the server returns', () {
    final d = OnvifDiscovery.fromJson({
      'brand': 'HIKVISION',
      'device': {'manufacturer': 'HIKVISION', 'model': 'DS-7608NI'},
      'streams': [
        {'profile': 'p1', 'name': 'main', 'codec': 'H265', 'width': 2560, 'height': 1440, 'rtsp_path': '/Streaming/Channels/101', 'rtsp_port': 554},
        {'profile': 'p2', 'codec': 'H264', 'rtsp_path': '/Streaming/Channels/102'},
        {'profile': 'bad'},
      ],
    });
    expect(d.brand, 'Hikvision');
    expect(d.streams.length, 2);
    expect(d.streams.first.isH265, isTrue);
    expect(d.streams.first.label, 'main  H265  2560x1440');
    expect(d.streams.last.rtspPort, 554);
    expect(d.streams.last.isH265, isFalse);
  });

  test('an unknown maker has no brand and an empty answer has no streams', () {
    final d = OnvifDiscovery.fromJson({'brand': '', 'device': {}, 'streams': null});
    expect(d.brand, isNull);
    expect(d.streams, isEmpty);
  });
}
