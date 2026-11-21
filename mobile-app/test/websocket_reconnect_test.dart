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

class MockWebSocketChannel extends StreamChannelMixin implements WebSocketChannel {
  final Uri uri;
  final StreamController<dynamic> _controller = StreamController<dynamic>.broadcast();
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

  void emitError(dynamic error) {
    _controller.addError(error);
  }

  void emitDone() {
    _controller.close();
  }
}

void main() {
  group('ORDER 3: WebSocket Client Hardening (ADR-017 & Reconnect Backoff)', () {
    late ApiService apiService;
    late List<Uri> connectedUris;
    late List<MockWebSocketChannel> mockChannels;
    late int ticketRequestCount;

    setUp(() {
      connectedUris = [];
      mockChannels = [];
      ticketRequestCount = 0;

      final mockHttpClient = MockClient((request) async {
        if (request.url.path.endsWith('/ws-ticket')) {
          ticketRequestCount++;
          return http.Response(
            '{"ticket":"short_lived_ticket_${ticketRequestCount}_valid"}',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{"error":"not found"}', 404);
      });

      apiService = ApiService(
        baseUrl: 'http://localhost:8080',
        wsUrl: 'ws://localhost:8080/api/v1/ws',
        client: mockHttpClient,
      );

      // Set user session auth token
      apiService.setAuthToken('eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.sensitive_user_jwt_token_never_in_url');

      apiService.channelFactory = (uri) {
        connectedUris.add(uri);
        final ch = MockWebSocketChannel(uri);
        mockChannels.add(ch);
        return ch;
      };
    });

    tearDown(() {
      apiService.disconnectWebSocket();
    });

    test('Single short-lived ticket fetched per connect; JWT token NEVER passed in query string', () async {
      apiService.connectWebSocket('11111111-1111-1111-1111-111111111111', (event) {});

      // Allow microtask / async ticket fetch to resolve
      await Future.delayed(const Duration(milliseconds: 20));

      expect(ticketRequestCount, 1);
      expect(connectedUris.length, 1);

      final connectedUrl = connectedUris.first.toString();
      // Verifies short-lived ticket is present
      expect(connectedUrl, contains('?ticket=short_lived_ticket_1_valid'));
      // STRICT INVARIANT: JWT Bearer auth token must NEVER appear in the WebSocket URL query
      expect(connectedUrl, isNot(contains('sensitive_user_jwt_token')));
    });

    test('One connection per session held by repository (deduplicates concurrent connect calls)', () async {
      apiService.connectWebSocket('11111111-1111-1111-1111-111111111111', (event) {});
      await Future.delayed(const Duration(milliseconds: 20));

      expect(connectedUris.length, 1);

      // Second connectWebSocket call for the SAME site returns existing active connection
      apiService.connectWebSocket('11111111-1111-1111-1111-111111111111', (event) {});
      await Future.delayed(const Duration(milliseconds: 20));

      // No redundant connection opened
      expect(connectedUris.length, 1);
      expect(ticketRequestCount, 1);
    });

    test('Exponential backoff connects over 60 seconds with onDone / onError handler', () {
      fakeAsync((async) {
        final List<Duration> observedDelays = [];
        apiService.onReconnectScheduled = (attempt, delay) {
          observedDelays.add(delay);
        };

        // Custom ticket fetcher for synchronous time simulation
        int fakeTicketCounter = 0;
        apiService.ticketFetcher = (siteId) async {
          fakeTicketCounter++;
          return 'mock_ticket_$fakeTicketCounter';
        };

        // Initiate connection at t = 0
        apiService.connectWebSocket('11111111-1111-1111-1111-111111111111', (event) {});
        async.flushMicrotasks();

        // Initial connect attempt #1 at t = 0
        expect(apiService.connectCount, 1);
        expect(mockChannels.length, 1);

        // Simulate connection drop via onDone (or onError)
        mockChannels.last.emitDone();
        async.flushMicrotasks();

        // Reconnect scheduled with 1s delay (attempt 1)
        expect(observedDelays.length, 1);
        expect(observedDelays[0], const Duration(seconds: 1));

        // Advance clock by 60 seconds of continuous failure
        // Expected timeline:
        // t=0s: connect 1 fails -> delay 1s
        // t=1s: connect 2 fails -> delay 2s
        // t=3s: connect 3 fails -> delay 4s
        // t=7s: connect 4 fails -> delay 8s
        // t=15s: connect 5 fails -> delay 16s
        // t=31s: connect 6 fails -> delay 32s
        // t=63s: connect 7 scheduled at 63s (beyond 60s window)

        // Elapse in increments and trigger immediate drop on each connect
        for (int second = 1; second <= 60; second++) {
          async.elapse(const Duration(seconds: 1));
          async.flushMicrotasks();
          if (mockChannels.isNotEmpty && !mockChannels.last._sink.isClosed) {
            mockChannels.last.emitDone();
            async.flushMicrotasks();
          }
        }

        // Over 60 seconds of failure: exactly 6 connect attempts occur (exponential backoff)
        // rather than hundreds of unthrottled reconnects
        expect(apiService.connectCount, 6,
            reason: 'Exponential backoff (1s, 2s, 4s, 8s, 16s, 32s) must produce exactly 6 connects in 60s');

        // Verify exponential backoff delays were strictly: 1s, 2s, 4s, 8s, 16s, 32s
        expect(observedDelays, [
          const Duration(seconds: 1),
          const Duration(seconds: 2),
          const Duration(seconds: 4),
          const Duration(seconds: 8),
          const Duration(seconds: 16),
          const Duration(seconds: 32),
        ]);

        // Each connect attempt minted a distinct short-lived ticket
        expect(fakeTicketCounter, 6);

        // Disconnecting stops any further reconnects
        apiService.disconnectWebSocket();
        async.elapse(const Duration(seconds: 60));
        expect(apiService.connectCount, 6);
      });
    });
  });
}
