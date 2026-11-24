/// Brands that have a known RTSP path layout. Nothing is chosen for the user.
const List<String> kCameraBrands = ['Dahua', 'Hikvision', 'Custom / Other'];

/// Builds the RTSP stream path for a brand, channel (1-256) and stream ('main' or 'sub').
/// Returns null until all three are valid, or for Custom / Other.
String? vendorStreamPath(String? brand, int? channel, String? stream) {
  if (brand == null || channel == null || channel < 1 || channel > 256) {
    return null;
  }
  if (stream != 'main' && stream != 'sub') return null;
  final main = stream == 'main';
  switch (brand) {
    case 'Dahua':
      return '/cam/realmonitor?channel=$channel&subtype=${main ? 0 : 1}';
    case 'Hikvision':
      return '/Streaming/Channels/${channel * 100 + (main ? 1 : 2)}';
  }
  return null;
}
