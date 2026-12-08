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

// The area around the picture (when its shape differs from the box) takes the page theme, never black.
String _backgroundCss(Color? background) => background == null
    ? 'transparent'
    : 'rgb(${(background.r * 255).round()},${(background.g * 255).round()},${(background.b * 255).round()})';

/// Plays the clip bytes (already fetched with the operator's auth header) in a native
/// browser video element through a blob URL, so seeking and fullscreen work.
Widget buildClipPlayer(Uint8List bytes, String id, {Color? background}) {
  final bg = _backgroundCss(background);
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

/// Streams the clip from a ticketed URL (media tickets: the ADR-017 pattern
/// for media) in a native browser video element. The browser fetches and
/// ranges the file itself, so playback starts at once instead of waiting
/// for the whole clip to download through Dart. When the element reports a
/// load failure — the ticket expired, or the connection dropped —
/// [onStreamError] lets the caller hand back a fresh URL; the replacement
/// element resumes at the position the old one stopped at.
Widget buildClipPlayerFromUrl(String url, String id,
    {Color? background, void Function()? onStreamError}) {
  final bg = _backgroundCss(background);
  final viewType = 'violation-clip-$id-url-${url.hashCode}-$bg';
  if (_registered.add(viewType)) {
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int viewId) {
      final v = web.HTMLVideoElement()
        ..src = url
        ..controls = true
        ..autoplay = true
        ..muted = true
        ..loop = true;
      final previous = _videos[id];
      _videos[id] = v;
      if (previous != null && previous.currentTime > 0) {
        final resumeAt = previous.currentTime;
        final void Function(web.Event) resume = (_) {
          try {
            v.currentTime = resumeAt;
          } catch (_) {
            // The position is past the end of this file (a different
            // clip was minted); starting over is the honest answer.
          }
        };
        v.addEventListener('loadedmetadata', resume.toJS);
      }
      if (onStreamError != null) {
        final void Function(web.Event) reportError = (_) => onStreamError();
        v.addEventListener('error', reportError.toJS);
      }
      v.setAttribute('playsinline', 'true');
      v.style.width = '100%';
      v.style.height = '100%';
      v.style.backgroundColor = bg;
      return v;
    });
  }
  return HtmlElementView(viewType: viewType);
}
