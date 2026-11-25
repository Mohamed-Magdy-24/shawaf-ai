import 'dart:async';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/services/api_service.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stream_channel/stream_channel.dart';

class MockWebSocketSink implements WebSocketSink {
  bool isClosed = false;

  @override
  void add(dynamic data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future addStream(Stream stream) async {}

  @override
  Future close([int? closeCode, String? closeReason]) async {
    isClosed = true;
  }

  @override
  Future get done => Future.value();
}

class MockWebSocketChannel with StreamChannelMixin implements WebSocketChannel {
  final Uri uri;
  final StreamController<dynamic> _controller =
      StreamController<dynamic>.broadcast();
  final MockWebSocketSink _sink = MockWebSocketSink();

  MockWebSocketChannel(this.uri);

  @override
  Stream get stream => _controller.stream;

  @override
  WebSocketSink get sink => _sink;

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Future<void> get ready => Future.value();

  void emitMessage(String m) {
    _controller.add(m);
  }

  void emitError(dynamic error) {
    _controller.addError(error);
  }

  void emitDone() {
    _controller.close();
  }
}

void main() {
  test('server resync notice triggers onResync, events still delivered',
      () async {
    final mockHttpClient = MockClient((request) async => http.Response(
        '{"ticket":"t"}', 200,
        headers: {'content-type': 'application/json'}));
    final api = ApiService(
        baseUrl: 'http://localhost:8080',
        wsUrl: 'ws://localhost:8080/api/v1/ws',
        client: mockHttpClient);
    api.setAuthToken('x');
    late MockWebSocketChannel ch;
    api.channelFactory = (uri) => ch = MockWebSocketChannel(uri);
    var resyncs = 0;
    var events = 0;
    api.onResync = () => resyncs++;
    api.connectWebSocket('s1', (_) => events++);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    ch.emitMessage('{"type":"resync"}');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(resyncs, 1);
    expect(events, 0);
    ch.emitMessage('{"type":"other"}');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(resyncs, 1);
    api.disconnectWebSocket();
  });
}
