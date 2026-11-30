import 'dart:typed_data';
import 'package:flutter/widgets.dart';

/// Video playback is implemented for the web build only.
Widget buildClipPlayer(Uint8List bytes, String id, {Color? background}) =>
    const Center(child: Text('Video playback is available in the web app.'));

bool enterClipFullscreen(String id) => false;
