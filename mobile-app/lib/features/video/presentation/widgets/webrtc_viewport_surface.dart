part of 'webrtc_viewport.dart';

/// The picture area and state labels of the live viewport.
extension _WebRtcViewportSurface on _WebRtcViewportState {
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
          const SizedBox(height: 8),
          const Text('ACCESS DENIED'),
          const Text('Your account cannot view this video. Contact your IT admin.',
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

  /// The UTC clock label. Only this label rebuilds each second.
  Widget _buildClockBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.canvas.withValues(alpha: 0.85),
        borderRadius: AppSpacing.roundedXs,
        border: Border.all(color: AppColors.borderline),
      ),
      child: ValueListenableBuilder<DateTime>(
        valueListenable: _currentUtc,
        builder: (_, now, __) => Text(
          _formatUtcTime(now),
          style: AppTypography.tabularMonoSmall.copyWith(
            color: AppColors.muted,
            fontSize: 9,
          ),
        ),
      ),
    );
  }

  bool _isCoverageLost(Camera camera) {
    if (!camera.isActive) return true;
    return camera.healthStatus.toUpperCase() == 'COVERAGE_LOST';
  }

  void _startClock() {
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) _currentUtc.value = DateTime.now().toUtc();
    });
  }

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
}
