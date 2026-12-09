import 'package:equatable/equatable.dart';

/// One dwell episode at a dwell door (spec: PERSON_IDENTITY_AND_REPORTS.md):
/// opened by an entry crossing of the door's dual tripwires and closed by
/// the matching exit crossing. Door crossings only — there is no sensing
/// inside the room, ever.
///
/// [exitedAt] is null while the person is still inside; [durationSec] is
/// then the time elapsed so far, as the server reports it.
class DwellEpisode extends Equatable {
  final String id;
  final String doorId;
  final String doorName;
  final DateTime? enteredAt;
  final DateTime? exitedAt;
  final int durationSec;
  final bool overThreshold;

  const DwellEpisode({
    required this.id,
    required this.doorId,
    required this.doorName,
    this.enteredAt,
    this.exitedAt,
    this.durationSec = 0,
    this.overThreshold = false,
  });

  bool get stillInside => exitedAt == null;

  factory DwellEpisode.fromJson(Map<String, dynamic> j) => DwellEpisode(
        id: '${j['id'] ?? ''}',
        doorId: '${j['door_id'] ?? ''}',
        doorName: j['door_name'] as String? ?? '',
        enteredAt: DateTime.tryParse('${j['entered_at'] ?? ''}'),
        exitedAt: DateTime.tryParse('${j['exited_at'] ?? ''}'),
        durationSec: (j['duration_sec'] as num?)?.toInt() ?? 0,
        overThreshold: j['over_threshold'] as bool? ?? false,
      );

  @override
  List<Object?> get props =>
      [id, doorId, doorName, enteredAt, exitedAt, durationSec, overThreshold];
}

/// The per-person dwell totals shown in the monthly report and the person
/// detail: how often, how long in total, how often over the door's
/// threshold, and the single longest stay.
class DwellSummary extends Equatable {
  final int visits;
  final int totalDurationSec;
  final int overThresholdCount;
  final int longestDurationSec;

  const DwellSummary({
    this.visits = 0,
    this.totalDurationSec = 0,
    this.overThresholdCount = 0,
    this.longestDurationSec = 0,
  });

  /// The wire keys are the backend's canonical dwell summary
  /// (`visits`, `total_sec`, `over_threshold`, `longest_sec`) — the same
  /// shape the monthly report embeds per person.
  factory DwellSummary.fromJson(Map<String, dynamic> j) => DwellSummary(
        visits: (j['visits'] as num?)?.toInt() ?? 0,
        totalDurationSec: (j['total_sec'] as num?)?.toInt() ?? 0,
        overThresholdCount: (j['over_threshold'] as num?)?.toInt() ?? 0,
        longestDurationSec: (j['longest_sec'] as num?)?.toInt() ?? 0,
      );

  @override
  List<Object?> get props =>
      [visits, totalDurationSec, overThresholdCount, longestDurationSec];
}

/// Everything the person detail shows about dwell: the totals plus the
/// individual episodes, newest first as the server returns them.
class PersonDwell extends Equatable {
  final DwellSummary summary;
  final List<DwellEpisode> episodes;

  const PersonDwell({this.summary = const DwellSummary(), this.episodes = const []});

  factory PersonDwell.fromJson(Map<String, dynamic> j) => PersonDwell(
        summary: j['summary'] is Map
            ? DwellSummary.fromJson((j['summary'] as Map).cast<String, dynamic>())
            : const DwellSummary(),
        episodes: [
          for (final e in ((j['episodes'] as List?) ?? const []))
            DwellEpisode.fromJson((e as Map).cast<String, dynamic>()),
        ],
      );

  @override
  List<Object?> get props => [summary, episodes];
}
