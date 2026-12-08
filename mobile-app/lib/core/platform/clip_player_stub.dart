import 'dart:typed_data';
import 'package:flutter/widgets.dart';

/// Video playback is implemented for the web build only.
Widget buildClipPlayer(Uint8List bytes, String id, {Color? background}) =>
    const Center(child: Text('Video playback is available in the web app.'));

/// The ticketed-URL twin of [buildClipPlayer]: the web build streams the
/// clip from the URL, other builds show the same notice as the byte player.
Widget buildClipPlayerFromUrl(String url, String id,
        {Color? background, void Function()? onStreamError}) =>
    const Center(child: Text('Video playback is available in the web app.'));

bool enterClipFullscreen(String id) => false;
