/// What a camera or NVR said about itself over ONVIF: its brand and the streams it offers.
class OnvifStream {
  final String profile, name, codec, rtspPath;
  final int width, height, rtspPort;
  const OnvifStream({
    required this.profile,
    required this.name,
    required this.codec,
    required this.rtspPath,
    required this.width,
    required this.height,
    required this.rtspPort,
  });

  static OnvifStream? tryParse(dynamic j) {
    if (j is! Map || j['rtsp_path'] is! String || (j['rtsp_path'] as String).isEmpty) return null;
    int n(dynamic v) => v is int ? v : 0;
    return OnvifStream(
      profile: j['profile'] is String ? j['profile'] as String : '',
      name: j['name'] is String ? j['name'] as String : '',
      codec: j['codec'] is String ? j['codec'] as String : '',
      rtspPath: j['rtsp_path'] as String,
      width: n(j['width']),
      height: n(j['height']),
      rtspPort: n(j['rtsp_port']) > 0 ? n(j['rtsp_port']) : 554,
    );
  }

  bool get isH265 => codec == 'H265';

  /// One line for the list: "main  H265  2560x1440".
  String get label {
    final size = width > 0 && height > 0 ? '  ${width}x$height' : '';
    final title = name.isEmpty ? profile : name;
    return '$title  $codec$size'.trim();
  }
}

class OnvifDiscovery {
  final String manufacturer, model;

  /// The brand name the add-camera form uses (Dahua, Hikvision) or null when it is another maker.
  final String? brand;
  final List<OnvifStream> streams;
  const OnvifDiscovery({required this.manufacturer, required this.model, required this.brand, required this.streams});

  factory OnvifDiscovery.fromJson(Map<String, dynamic> j) {
    final device = j['device'] is Map ? j['device'] as Map : const {};
    final raw = j['brand'] is String ? (j['brand'] as String).toUpperCase() : '';
    return OnvifDiscovery(
      manufacturer: device['manufacturer'] is String ? device['manufacturer'] as String : '',
      model: device['model'] is String ? device['model'] as String : '',
      brand: raw == 'HIKVISION' ? 'Hikvision' : raw == 'DAHUA' ? 'Dahua' : null,
      streams: [
        for (final s in (j['streams'] is List ? j['streams'] as List : const []))
          if (OnvifStream.tryParse(s) case final p?) p
      ],
    );
  }
}
