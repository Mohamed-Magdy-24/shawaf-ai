import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/errors/exceptions.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../models/models.dart';
import '../../../cameras/domain/repositories/camera_repository.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import 'bounding_box_painter.dart';
import 'detection_overlay.dart';

enum StreamViewState { connecting, streaming, offline, failed, accessDenied }

class WebRtcViewport extends StatefulWidget {
  final Camera camera;
  final String
      streamProfile; // 'sub' for wall view (360p), 'main' for inspection view (1080p)
  final List<BoundingBox> detections;
  final bool showBoundingBoxes;
  final bool showTelemetryHud;
  final VoidCallback? onSnapshot;
  final VoidCallback? onToggleFullscreen;

  /// Receives the real decoded video size once the stream reports it (used to map clicks).
  final ValueNotifier<Size?>? videoSize;

  const WebRtcViewport({
    super.key,
    required this.camera,
    this.streamProfile = 'sub',
    this.detections = const [],
    this.showBoundingBoxes = true,
    this.showTelemetryHud = true,
    this.onSnapshot,
    this.onToggleFullscreen,
    this.videoSize,
  });

  @override
  State<WebRtcViewport> createState() => _WebRtcViewportState();
}

class _WebRtcViewportState extends State<WebRtcViewport> {
  final RTCVideoRenderer _renderer = RTCVideoRenderer();
  bool _isRendererInitialized = false;
  RTCPeerConnection? _peerConnection;
  StreamViewState _viewState = StreamViewState.connecting;
  String? _errorMessage;

  Timer? _reconnectTimer;
  Timer? _clockTimer;
  Timer? _mediaHealthTimer;
  num _receivedBytes = -1;
  DateTime _lastMediaProgress = DateTime.now();
  DateTime _currentUtc = DateTime.now().toUtc();
  int _reconnectAttempts = 0;
  int _connectionSessionId = 0;
  static const int _maxBackoffSeconds = 60;

  @override
  void initState() {
    super.initState();
    _startClock();
    _initializeWebRTC();
  }

  @override
  void didUpdateWidget(covariant WebRtcViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasCoverageLost = _isCoverageLost(oldWidget.camera);
    final isNowCoverageLost = _isCoverageLost(widget.camera);

    if (oldWidget.camera.id != widget.camera.id ||
        oldWidget.streamProfile != widget.streamProfile) {
      _manualReconnect();
    } else if (isNowCoverageLost && !wasCoverageLost) {
      _handleStreamInterruption(
          'STREAM OFFLINE · COVERAGE LOST: Heartbeat missed (NFR-OBS-002)');
    } else if (!isNowCoverageLost && wasCoverageLost) {
      _manualReconnect();
    }
  }

  // Live viewing is on demand: the relay opens the camera itself. A missing or
  // stale worker heartbeat only means inference is not running, so it must not
  // block the player. Only a disabled camera or an explicit watchdog
  // COVERAGE_LOST flag does.
  bool _isCoverageLost(Camera camera) {
    if (!camera.isActive) return true;
    return camera.healthStatus.toUpperCase() == 'COVERAGE_LOST';
  }

  void _startClock() {
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => _currentUtc = DateTime.now().toUtc());
      }
    });
  }

  final ValueNotifier<Size?> _renderedSize = ValueNotifier<Size?>(null);

  Future<void> _ensureRendererInitialized() async {
    if (!_isRendererInitialized) {
      await _renderer.initialize();
      _isRendererInitialized = true;
      _renderer.onResize = () {
        final w = _renderer.videoWidth, h = _renderer.videoHeight;
        if (w > 0 && h > 0) {
          widget.videoSize?.value = Size(w.toDouble(), h.toDouble());
          _renderedSize.value = Size(w.toDouble(), h.toDouble());
        }
      };
    }
  }

  Future<void> _initializeWebRTC() async {
    if (!mounted) return;

    final sessionId = ++_connectionSessionId;

    if (_isCoverageLost(widget.camera)) {
      _handleStreamInterruption(
          'STREAM OFFLINE · COVERAGE LOST: Heartbeat missed (NFR-OBS-002)');
      return;
    }

    setState(() {
      _viewState = StreamViewState.connecting;
      _errorMessage = null;
    });

    try {
      await _ensureRendererInitialized();
      if (!mounted || sessionId != _connectionSessionId) return;

      // Clean up previous peer connection if any
      await _cleanUpConnection();
      if (!mounted || sessionId != _connectionSessionId) return;

      // Configure zero-trust peer connection
      final configuration = {
        // On-prem: the relay offers its own reachable candidate. No external STUN.
        'iceServers': <Map<String, dynamic>>[],
        'sdpSemantics': 'unified-plan',
      };

      final constraints = {
        'mandatory': {
          'OfferToReceiveAudio': false,
          'OfferToReceiveVideo': true,
        },
        'optional': [],
      };

      _peerConnection = await createPeerConnection(configuration, constraints);
      _receivedBytes = -1;
      _lastMediaProgress = DateTime.now();
      _mediaHealthTimer?.cancel();
      _mediaHealthTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
        final pc = _peerConnection;
        if (!mounted || pc == null || sessionId != _connectionSessionId) return;
        try {
          final stats = await pc.getStats();
          num bytes = 0;
          for (final stat in stats) {
            if (stat.type == 'inbound-rtp') {
              final v = stat.values['bytesReceived'];
              if (v is num) bytes += v;
            }
          }
          if (!mounted || sessionId != _connectionSessionId) return;
          if (bytes > _receivedBytes) {
            _receivedBytes = bytes;
            _lastMediaProgress = DateTime.now();
          } else if (DateTime.now().difference(_lastMediaProgress) >
              const Duration(seconds: 12)) {
            _mediaHealthTimer?.cancel();
            await _cleanUpConnection();
            _handleStreamInterruption(
                'Video paused. Reconnecting and checking your session...');
          }
        } catch (_) {}
      });
      if (!mounted || sessionId != _connectionSessionId) {
        await _cleanUpConnection();
        return;
      }

      _peerConnection?.onTrack = (RTCTrackEvent event) async {
        if (event.track.kind == 'video') {
          final stream = event.streams.isNotEmpty
              ? event.streams[0]
              : await createLocalMediaStream('remote-${widget.camera.id}');
          if (event.streams.isEmpty) await stream.addTrack(event.track);
          if (mounted && sessionId == _connectionSessionId) {
            setState(() {
              _renderer.srcObject = stream;
              _viewState = StreamViewState.streaming;
              _reconnectAttempts = 0;
            });
          }
        }
      };

      _peerConnection?.onAddStream = (MediaStream stream) {
        if (mounted && sessionId == _connectionSessionId) {
          setState(() {
            _renderer.srcObject = stream;
            _viewState = StreamViewState.streaming;
            _reconnectAttempts = 0;
          });
        }
      };

      _peerConnection?.onConnectionState = (RTCPeerConnectionState state) {
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            state ==
                RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
          _handleStreamInterruption('WebRTC Connection $state');
        }
      };

      _peerConnection?.onIceConnectionState = (RTCIceConnectionState state) {
        if (state == RTCIceConnectionState.RTCIceConnectionStateFailed ||
            state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
          _handleStreamInterruption('WebRTC ICE Connection $state');
        }
      };

      // Unified-plan browsers need a real receive transceiver. Legacy
      // OfferToReceiveVideo constraints alone can produce SDP with no media/ICE.
      await _peerConnection!.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
          init:
              RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly));
      // Create offer for video receive-only
      final offer = await _peerConnection!.createOffer(constraints);
      final gathered = Completer<void>();
      _peerConnection!.onIceGatheringState = (state) {
        if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
            !gathered.isCompleted) gathered.complete();
      };
      await _peerConnection!.setLocalDescription(offer);
      await gathered.future
          .timeout(const Duration(seconds: 3), onTimeout: () {});
      final local = await _peerConnection!.getLocalDescription();

      if (!mounted || sessionId != _connectionSessionId) return;

      // SDP negotiation through edged Zero-Trust proxy endpoint
      Map<String, dynamic> sdpResp;
      try {
        final cubit = context.read<CameraStreamCubit>();
        sdpResp = await cubit.negotiateWebRTCSdp(
          widget.camera.siteId,
          widget.camera.id,
          local?.sdp ?? offer.sdp ?? '',
          streamProfile: widget.streamProfile,
        );
      } on ForbiddenException {
        rethrow;
      } catch (_) {
        if (sl.isRegistered<ICameraRepository>()) {
          sdpResp = await sl<ICameraRepository>().requestWebRTCSdp(
            widget.camera.siteId,
            widget.camera.id,
            local?.sdp ?? offer.sdp ?? '',
            streamProfile: widget.streamProfile,
          );
        } else {
          rethrow;
        }
      }

      if (!mounted || sessionId != _connectionSessionId) return;

      final answerSdp = sdpResp['sdp'] as String?;
      if (answerSdp != null && answerSdp.isNotEmpty) {
        await _peerConnection?.setRemoteDescription(
          RTCSessionDescription(answerSdp, 'answer'),
        );
        // An accepted SDP answer is not evidence of received video. onTrack
        // switches the view once a remote video track actually arrives.
      } else {
        throw Exception('Empty SDP answer from edged proxy');
      }
    } catch (e) {
      if (kDebugMode) {
        // In local test environments or without hardware acceleration
        debugPrint('[WebRtcViewport] Video pipeline notice: $e');
      }
      await _cleanUpConnection();
      if (e is ForbiddenException) {
        _reconnectTimer?.cancel();
        if (mounted)
          setState(() {
            _viewState = StreamViewState.accessDenied;
            _errorMessage =
                'Your account cannot view this video. Contact your IT admin.';
          });
      } else {
        _handleStreamInterruption(
            'Video unavailable. Check camera, server and connection.');
      }
    }
  }

  void _handleStreamInterruption(String reason) {
    if (!mounted) return;
    // Closing a failed peer connection fires further ICE/connection callbacks.
    // One failure schedules one retry, not several.
    if (_viewState == StreamViewState.offline &&
        (_reconnectTimer?.isActive ?? false)) {
      return;
    }
    _reconnectAttempts++;
    // 5, 10, 20, 40, then 60 seconds between automatic retries.
    final backoffSec = (5 * (1 << (_reconnectAttempts - 1).clamp(0, 4)))
        .clamp(5, _maxBackoffSeconds);

    setState(() {
      _viewState = StreamViewState.offline;
      _errorMessage = reason;
    });

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: backoffSec), () {
      if (mounted && _viewState != StreamViewState.streaming) {
        _initializeWebRTC();
      }
    });
  }

  Future<void> _manualReconnect() async {
    _reconnectTimer?.cancel();
    _reconnectAttempts = 0;
    await _cleanUpConnection();
    await _initializeWebRTC();
  }

  Future<void> _cleanUpConnection() async {
    _mediaHealthTimer?.cancel();
    try {
      _renderer.srcObject = null;
      await _peerConnection?.close();
      await _peerConnection?.dispose();
    } catch (_) {}
    _peerConnection = null;
  }

  @override
  void dispose() {
    _renderedSize.dispose();
    _clockTimer?.cancel();
    _reconnectTimer?.cancel();
    _connectionSessionId++;
    _cleanUpConnection();
    if (_isRendererInitialized) {
      try {
        _renderer.dispose();
      } catch (_) {}
      _isRendererInitialized = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = widget.camera;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.canvas,
        borderRadius: AppSpacing.roundedSm,
        border: Border.all(
          color: _viewState == StreamViewState.offline
              ? AppColors.crimson
              : AppColors.borderline,
          width: 1.0,
        ),
      ),
      child: ClipRRect(
        borderRadius: AppSpacing.roundedSm,
        child: AspectRatio(
          aspectRatio: 16.0 / 9.0,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. Live WebRTC Stream / Status State View
              _buildStreamSurface(),

              // 2. AI Bounding Box Detection Overlay
              if (widget.showBoundingBoxes && widget.detections.isNotEmpty)
                CustomPaint(
                  painter: BoundingBoxPainter(
                    bboxes: widget.detections,
                    showLabels: true,
                    showConfidence: true,
                  ),
                ),

              // 2b. Real worker detections (people, track ids, restricted zone). Only for the
              // sub stream: that is the stream the worker analyses, so coordinates line up.
              if (widget.showBoundingBoxes && widget.streamProfile == 'sub' && _viewState == StreamViewState.streaming)
                DetectionOverlay(siteId: camera.siteId, cameraId: camera.id, videoSize: _renderedSize),

              // 3. Top Telemetry HUD
              if (widget.showTelemetryHud)
                Positioned(
                  top: 8,
                  left: 8,
                  right: 8,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: AppColors.canvas.withValues(alpha: 0.85),
                            borderRadius: AppSpacing.roundedXs,
                            border: Border.all(color: AppColors.borderline),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _getStatusColor(),
                                ),
                              ),
                              AppSpacing.hGap6,
                              Flexible(
                                child: Text(
                                  '${camera.name.toUpperCase()} · ${widget.streamProfile == "sub" ? "SUB REQUEST" : "MAIN REQUEST"}',
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      AppTypography.tabularMonoSmall.copyWith(
                                    color: AppColors.ink,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 9,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      AppSpacing.hGap8,
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.canvas.withValues(alpha: 0.85),
                          borderRadius: AppSpacing.roundedXs,
                          border: Border.all(color: AppColors.borderline),
                        ),
                        child: Text(
                          _formatUtcTime(_currentUtc),
                          style: AppTypography.tabularMonoSmall.copyWith(
                            color: AppColors.muted,
                            fontSize: 9,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // 4. Bottom HUD
              Positioned(
                bottom: 8,
                left: 8,
                right: 8,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.panel.withValues(alpha: 0.85),
                        borderRadius: AppSpacing.roundedXs,
                      ),
                      child: Text(
                        'FPS: ${camera.currentFPS > 0 ? camera.currentFPS.toStringAsFixed(1) : camera.fpsTargetLabel} / ${camera.fpsTargetLabel}',
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.muted,
                          fontSize: 8,
                        ),
                      ),
                    ),
                    if (widget.onToggleFullscreen != null)
                      IconButton(
                        icon: Icon(Icons.fullscreen,
                            size: 16, color: AppColors.ink),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: widget.onToggleFullscreen,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStreamSurface() {
    switch (_viewState) {
      case StreamViewState.streaming:
        return RTCVideoView(
          _renderer,
          objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
        );

      case StreamViewState.connecting:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.0,
                  color: AppColors.cobalt,
                ),
              ),
              AppSpacing.vGap12,
              Text(
                _reconnectAttempts > 0
                    ? 'RECONNECTING VIDEO · CHECKING YOUR SESSION...'
                    : 'CONNECTING LIVE WEBRTC STREAM...',
                style: AppTypography.tabularMonoSmall.copyWith(
                  color: AppColors.muted,
                  fontSize: 10,
                ),
              ),
            ],
          ),
        );

      case StreamViewState.accessDenied:
        return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.lock_outline, color: AppColors.crimson, size: 28),
          SizedBox(height: 8),
          Text('ACCESS DENIED'),
          Text('Your account cannot view this video. Contact your IT admin.',
              textAlign: TextAlign.center),
        ]));
      case StreamViewState.offline:
      case StreamViewState.failed:
        return Center(
          child: Padding(
            padding: AppSpacing.p16,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.videocam_off_outlined,
                    color: AppColors.crimson, size: 28),
                AppSpacing.vGap8,
                Text(
                  _isCoverageLost(widget.camera)
                      ? 'STREAM OFFLINE · COVERAGE LOST'
                      : 'LIVE VIEW UNAVAILABLE',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: AppColors.crimson,
                    fontWeight: FontWeight.bold,
                    fontSize: 10,
                  ),
                ),
                AppSpacing.vGap4,
                Text(
                  _errorMessage ??
                      'Camera connection lost or stream proxy unavailable.',
                  style: AppTypography.bodySmall
                      .copyWith(color: AppColors.muted, fontSize: 10),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                AppSpacing.vGap12,
                OutlinedButton.icon(
                  icon: const Icon(Icons.refresh, size: 12),
                  label: const Text('RECONNECT NOW',
                      style: TextStyle(fontSize: 10)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.cobalt,
                    side: BorderSide(color: AppColors.borderline),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  ),
                  onPressed: _manualReconnect,
                ),
              ],
            ),
          ),
        );
    }
  }

  Color _getStatusColor() {
    switch (_viewState) {
      case StreamViewState.streaming:
        return AppColors.emerald;
      case StreamViewState.connecting:
        return AppColors.amber;
      case StreamViewState.offline:
      case StreamViewState.failed:
      case StreamViewState.accessDenied:
        return AppColors.crimson;
    }
  }

  String _formatUtcTime(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final h = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$y-$m-$d $h:$min:$s UTC';
  }
}
