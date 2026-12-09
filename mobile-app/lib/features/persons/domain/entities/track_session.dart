import 'package:equatable/equatable.dart';

/// Whether a designated-person tracking session is running.
enum TrackStatus {
  active('active'),
  ended('ended'),
  notTracking('not_tracking');

  final String wire;

  const TrackStatus(this.wire);

  static TrackStatus fromWire(String? value) => TrackStatus.values.firstWhere(
        (s) => s.wire == value,
        orElse: () => TrackStatus.notTracking,
      );
}

/// How the current camera can zoom on the tracked person, as the server
/// reports the camera's real capability. Fixed cameras without a crop
/// pipeline report [none] — the UI never fakes a zoom it cannot do.
enum TrackZoomMode {
  ptz('ptz'),
  crop('crop'),
  none('none');

  final String wire;

  const TrackZoomMode(this.wire);

  static TrackZoomMode fromWire(String? value) => TrackZoomMode.values.firstWhere(
        (m) => m.wire == value,
        orElse: () => TrackZoomMode.none,
      );
}

/// One camera sighting in the tracked person's path.
class TrackSighting extends Equatable {
  final String cameraId;
  final String cameraName;
  final DateTime? enteredAt;
  final DateTime? exitedAt;

  const TrackSighting({
    required this.cameraId,
    required this.cameraName,
    this.enteredAt,
    this.exitedAt,
  });

  bool get isCurrent => exitedAt == null;

  factory TrackSighting.fromJson(Map<String, dynamic> j) => TrackSighting(
        cameraId: '${j['camera_id'] ?? ''}',
        cameraName: j['camera_name'] as String? ?? '',
        enteredAt: DateTime.tryParse('${j['entered_at'] ?? ''}'),
        exitedAt: DateTime.tryParse('${j['exited_at'] ?? ''}'),
      );

  @override
  List<Object?> get props => [cameraId, cameraName, enteredAt, exitedAt];
}

/// A designated-person tracking session, as the swarm coordinator reports
/// it (spec: PERSON_IDENTITY_AND_REPORTS.md). Tracking is operator-
/// initiated, time-boxed and audit-logged on the server.
///
/// [liveFeedAvailable] is the server's own statement that position updates
/// are pushed live for this session. Until the coordinator's live feed is
/// connected, it answers false and the UI says so plainly, showing the
/// last recorded position with a manual refresh — never a simulated feed.
class TrackSession extends Equatable {
  final String personId;
  final TrackStatus status;
  final DateTime? startedAt;
  final DateTime? expiresAt;
  final TrackSighting? current;
  final List<TrackSighting> trail;
  final TrackZoomMode zoomMode;
  final bool liveFeedAvailable;

  const TrackSession({
    required this.personId,
    this.status = TrackStatus.notTracking,
    this.startedAt,
    this.expiresAt,
    this.current,
    this.trail = const [],
    this.zoomMode = TrackZoomMode.none,
    this.liveFeedAvailable = false,
  });

  bool get isActive => status == TrackStatus.active;

  factory TrackSession.fromJson(Map<String, dynamic> j) => TrackSession(
        personId: '${j['person_id'] ?? ''}',
        status: TrackStatus.fromWire(j['status'] as String?),
        startedAt: DateTime.tryParse('${j['started_at'] ?? ''}'),
        expiresAt: DateTime.tryParse('${j['expires_at'] ?? ''}'),
        current: j['current'] is Map
            ? TrackSighting.fromJson((j['current'] as Map).cast<String, dynamic>())
            : null,
        trail: [
          for (final s in ((j['trail'] as List?) ?? const []))
            TrackSighting.fromJson((s as Map).cast<String, dynamic>()),
        ],
        zoomMode: TrackZoomMode.fromWire(j['zoom_mode'] as String?),
        liveFeedAvailable: j['live_feed'] as bool? ?? false,
      );

  @override
  List<Object?> get props =>
      [personId, status, startedAt, expiresAt, current, trail, zoomMode, liveFeedAvailable];
}
