import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

final Set<String> _registered = {};
final Map<String, web.HTMLVideoElement> _videos = {};

/// Puts the clip's video element into the browser's real fullscreen. Esc leaves it.
bool enterClipFullscreen(String id) {
  final v = _videos[id];
  if (v == null) return false;
  v.requestFullscreen();
  return true;
}

/// Plays the clip bytes (already fetched with the operator's auth header) in a native
/// browser video element through a blob URL, so seeking and fullscreen work.
Widget buildClipPlayer(Uint8List bytes, String id, {Color? background}) {
  // The area around the picture (when its shape differs from the box) takes the page theme, never black.
  final bg = background == null
      ? 'transparent'
      : 'rgb(${(background.r * 255).round()},${(background.g * 255).round()},${(background.b * 255).round()})';
  final viewType = 'violation-clip-$id-${bytes.length}-$bg';
  if (_registered.add(viewType)) {
    final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: 'video/mp4'));
    final url = web.URL.createObjectURL(blob);
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int viewId) {
      final v = web.HTMLVideoElement()
        ..src = url
        ..controls = true
        ..autoplay = true
        ..muted = true
        ..loop = true;
      _videos[id] = v;
      v.setAttribute('playsinline', 'true');
      v.style.width = '100%';
      v.style.height = '100%';
      v.style.backgroundColor = bg;
      return v;
    });
  }
  return HtmlElementView(viewType: viewType);
}
