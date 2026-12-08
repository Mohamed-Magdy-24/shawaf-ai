import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/errors/exceptions.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../models/models.dart';
import '../../../cameras/domain/repositories/camera_repository.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import 'bounding_box_painter.dart';
import 'detection_overlay.dart';

part 'webrtc_viewport_surface.dart';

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

  /// True only while video really plays. Lets a screen (the zone editor) pause actions that need a live picture.
  final ValueNotifier<bool>? liveState;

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
    this.liveState,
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
  // Ticks once a second; only the small timestamp label listens, so the video tree is not rebuilt.
  final ValueNotifier<DateTime> _currentUtc =
      ValueNotifier<DateTime>(DateTime.now().toUtc());
  int _reconnectAttempts = 0;
  // Time to wait for the FIRST video bytes (camera connect, relay, ICE, next keyframe), then for a stall of a running stream.
  // A stuck start is retried after this long instead of leaving a spinner.
  static const Duration _firstMediaGrace = Duration(seconds: 12);
  static const Duration _stallGrace = Duration(seconds: 6);
  bool _gotMedia = false;
  int _connectionSessionId = 0;
  static const int _maxBackoffSeconds = 60;
  // After this many failed automatic retries the player stops and waits for the person to press Reconnect.
  static const int _maxAutoRetries = 8;
  // Pressing Reconnect again while a connection is being set up is ignored for this long.
  static const Duration _manualCooldown = Duration(seconds: 2);
  DateTime _lastManualReconnect = DateTime.fromMillisecondsSinceEpoch(0);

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
          'Stream offline: the camera stopped sending frames.');
    } else if (!isNowCoverageLost && wasCoverageLost) {
      _manualReconnect();
    }
  }

  // Live viewing is on demand: the relay opens the camera itself. A missing or
  // stale worker heartbeat only means inference is not running, so it must not
  // block the player. Only a disabled camera or an explicit watchdog
  // COVERAGE_LOST flag does.

  final ValueNotifier<Size?> _renderedSize = ValueNotifier<Size?>(null);

  Future<void> _initializeWebRTC() async {
    if (!mounted) return;

    final sessionId = ++_connectionSessionId;

    if (_isCoverageLost(widget.camera)) {
      _handleStreamInterruption(
          'Stream offline: the camera stopped sending frames.');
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

      final created = await createPeerConnection(configuration, constraints);
      if (!mounted || sessionId != _connectionSessionId) {
        // A newer attempt started while this one was being created: close this one so it never leaks.
        try {
          await created.close();
          await created.dispose();
        } catch (_) {}
        return;
      }
      _peerConnection = created;
      _receivedBytes = -1;
      _gotMedia = false;
      _lastMediaProgress = DateTime.now();
      _mediaHealthTimer?.cancel();
      _mediaHealthTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
        final pc = _peerConnection;
        if (!mounted || pc == null || !identical(pc, created) || sessionId != _connectionSessionId) return;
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
            if (bytes > 0) _gotMedia = true;
            _lastMediaProgress = DateTime.now();
          } else if (DateTime.now().difference(_lastMediaProgress) >
              (_gotMedia ? _stallGrace : _firstMediaGrace)) {
            _mediaHealthTimer?.cancel();
            await _cleanUpConnection();
            _handleStreamInterruption(
                'Video paused. Reconnecting automatically...');
          }
        } catch (_) {}
      });
      if (!mounted || sessionId != _connectionSessionId) return;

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
        if (!mounted || sessionId != _connectionSessionId) return;
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            state ==
                RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
          _handleStreamInterruption('WebRTC Connection $state');
        }
      };

      _peerConnection?.onIceConnectionState = (RTCIceConnectionState state) {
        if (!mounted || sessionId != _connectionSessionId) return;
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
            !gathered.isCompleted) {
          gathered.complete();
        }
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
      if (!mounted || sessionId != _connectionSessionId) return;
      await _cleanUpConnection();
      if (e is ForbiddenException) {
        _reconnectTimer?.cancel();
        if (mounted) {
          setState(() {
            _viewState = StreamViewState.accessDenied;
            _errorMessage =
                'Your account cannot view this video. Contact your IT admin.';
          });
        }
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
    if (_reconnectAttempts > _maxAutoRetries) {
      _reconnectTimer?.cancel();
      setState(() {
        _viewState = StreamViewState.offline;
        _errorMessage =
            'Video unavailable after several tries. Check the camera, then press Reconnect.';
      });
      return;
    }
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
    final now = DateTime.now();
    // Ignore rapid repeat presses while a connection is already being set up.
    if (_viewState == StreamViewState.connecting &&
        now.difference(_lastManualReconnect) < _manualCooldown) {
      return;
    }
    _lastManualReconnect = now;
    _reconnectTimer?.cancel();
    _reconnectAttempts = 0;
    await _cleanUpConnection();
    await _initializeWebRTC();
  }

  Future<void> _cleanUpConnection() async {
    _mediaHealthTimer?.cancel();
    final old = _peerConnection;
    _peerConnection = null;
    try {
      _renderer.srcObject = null;
    } catch (_) {}
    try {
      old?.onTrack = null;
      old?.onAddStream = null;
      old?.onConnectionState = null;
      old?.onIceConnectionState = null;
      await old?.close();
      await old?.dispose();
    } catch (_) {}
  }

  @override
  void dispose() {
    _renderedSize.dispose();
    _clockTimer?.cancel();
    _currentUtc.dispose();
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
    final live = _viewState == StreamViewState.streaming;
    if (widget.liveState != null && widget.liveState!.value != live) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.liveState?.value = live;
      });
    }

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
              if (widget.showBoundingBoxes &&
                  _viewState == StreamViewState.streaming)
                DetectionOverlay(
                    siteId: camera.siteId,
                    cameraId: camera.id,
                    videoSize: _renderedSize),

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
                                  '${camera.name} · ${widget.streamProfile == "sub" ? "sub stream" : "main stream"}',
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
                      // The clock badge is fixed-width text: left inflexible it
                      // overflows this row on narrow tiles at large text scales.
                      // As a loose flex child it may give up space, and the
                      // FittedBox scales it down whole (never up) instead of
                      // clipping or wrapping it. The name pill keeps flex 1 and
                      // ellipsizes first, as it already does by design.
                      Flexible(
                        flex: 3,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: _buildClockBadge(),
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
                    if (camera.fpsSummary.isEmpty)
                      const SizedBox.shrink()
                    else
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.panel.withValues(alpha: 0.85),
                        borderRadius: AppSpacing.roundedXs,
                      ),
                      child: Text(
                        camera.fpsSummary,
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.muted,
                          fontSize: 8,
                        ),
                      ),
                    ),
                    if (widget.onToggleFullscreen != null)
                      IconButton(
                        icon: Icon(AppIcons.fullscreen,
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
}
