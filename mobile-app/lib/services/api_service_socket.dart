part of 'api_service.dart';

/// Live event WebSocket with ticket auth and reconnect backoff.
mixin _ApiSocket on _ApiCore {
  WebSocketChannel? _activeChannel;
  StreamSubscription? _activeSubscription;
  Timer? _reconnectTimer;
  bool _isDisposed = false;
  int _reconnectAttempts = 0;
  String? _activeSiteId;
  Function(SurveillanceEvent)? _activeOnEvent;

  // Injection hooks for testability and verification
  WebSocketChannel Function(Uri uri)? channelFactory;
  Future<String> Function(String siteId)? ticketFetcher;
  void Function(int attempt, Duration delay)? onReconnectScheduled;
  int connectCount = 0;

  /// Called when the server says its buffer for this client overflowed and
  /// events were dropped. The owner must refetch from the REST API.
  void Function()? onResync;

  WebSocketChannel? get activeChannel => _activeChannel;
  bool get isWebSocketConnected => _activeChannel != null && !_isDisposed;
  int get reconnectAttempts => _reconnectAttempts;

  WebSocketChannel? connectWebSocket(
      String siteId, Function(SurveillanceEvent) onEvent) {
    // One connection per session held by repository
    if (_activeChannel != null && _activeSiteId == siteId && !_isDisposed) {
      return _activeChannel;
    }

    _disconnectInternal(resetState: false);
    _isDisposed = false;
    _activeSiteId = siteId;
    _activeOnEvent = onEvent;
    _reconnectAttempts = 0;

    _establishWebSocketConnection();
    return _activeChannel;
  }

  Future<void> _establishWebSocketConnection() async {
    if (_isDisposed || _activeSiteId == null) return;
    connectCount++;

    try {
      // ORDER 3 / ADR-017: Single short-lived ticket fetched per connect (never pass auth token in query string)
      final String ticket;
      if (ticketFetcher != null) {
        ticket = await ticketFetcher!(_activeSiteId!);
      } else {
        ticket = await requestWsTicket(_activeSiteId!);
      }

      if (_isDisposed) return;

      final wsUri = Uri.parse('$wsUrl?ticket=$ticket');
      final channel = channelFactory != null
          ? channelFactory!(wsUri)
          : WebSocketChannel.connect(wsUri);

      _activeChannel = channel;

      _activeSubscription?.cancel();
      _activeSubscription = channel.stream.listen(
        (message) {
          // On successful message receipt, reset reconnect backoff
          _reconnectAttempts = 0;
          try {
            final data = jsonDecode(message.toString());
            if (data is Map && data['type'] == 'resync') {
              onResync?.call();
              return;
            }
            if (data['data'] != null) {
              final event = SurveillanceEvent.fromJson(
                  data['data'] as Map<String, dynamic>);
              if (event.siteId == _activeSiteId) {
                _activeOnEvent?.call(event);
              }
            }
          } catch (_) {}
        },
        onError: (err) {
          _handleWebSocketFailure();
        },
        onDone: () {
          _handleWebSocketFailure();
        },
      );
    } catch (_) {
      _handleWebSocketFailure();
    }
  }

  void _handleWebSocketFailure() {
    if (_isDisposed) return;
    _activeSubscription?.cancel();
    _activeSubscription = null;
    _activeChannel = null;

    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_isDisposed || _activeSiteId == null) return;
    _reconnectTimer?.cancel();

    _reconnectAttempts++;
    // Exponential backoff: 1s, 2s, 4s, 8s, 16s, 32s (capped at 32s)
    final delaySeconds = min(pow(2, _reconnectAttempts - 1).toInt(), 32);
    final delay = Duration(seconds: delaySeconds);

    onReconnectScheduled?.call(_reconnectAttempts, delay);

    _reconnectTimer = Timer(delay, () {
      if (!_isDisposed) {
        _establishWebSocketConnection();
      }
    });
  }

  void _disconnectInternal({bool resetState = true}) {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _activeSubscription?.cancel();
    _activeSubscription = null;
    try {
      _activeChannel?.sink.close();
    } catch (_) {}
    _activeChannel = null;
    if (resetState) {
      _activeSiteId = null;
      _activeOnEvent = null;
      _reconnectAttempts = 0;
    }
  }

  void disconnectWebSocket() {
    _isDisposed = true;
    _disconnectInternal(resetState: true);
  }
}
