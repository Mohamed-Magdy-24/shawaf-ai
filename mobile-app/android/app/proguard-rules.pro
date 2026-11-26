# flutter_webrtc and the Flutter engine ship their own consumer rules; keep WebRTC classes used via JNI.
-keep class org.webrtc.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
-dontwarn io.flutter.embedding.**
