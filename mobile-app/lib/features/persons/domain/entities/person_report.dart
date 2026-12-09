import 'package:equatable/equatable.dart';

import 'dwell_episode.dart';

/// One person's line in the monthly violation report (spec:
/// PERSON_IDENTITY_AND_REPORTS.md): totals, the breakdown by violation
/// type, the first/last violation of the month, and the person's dwell
/// totals at the site's dwell doors.
///
/// Rows arrive ordered by the server with the highest counts first, so
/// repeat offenders surface at the top; the UI keeps that order.
class PersonReportRow extends Equatable {
  final String personId;
  final String businessId;
  final String fullName;
  final String? photoEvidenceId;
  final int total;
  final Map<String, int> byType;
  final DateTime? firstAt;
  final DateTime? lastAt;
  final DwellSummary dwell;

  const PersonReportRow({
    required this.personId,
    required this.businessId,
    required this.fullName,
    this.photoEvidenceId,
    this.total = 0,
    this.byType = const {},
    this.firstAt,
    this.lastAt,
    this.dwell = const DwellSummary(),
  });

  bool get hasPhoto => photoEvidenceId != null && photoEvidenceId!.isNotEmpty;

  /// More than one violation in the month. The report's own definition of
  /// a repeat offender; the row is labelled, never coloured differently.
  bool get isRepeatOffender => total > 1;

  factory PersonReportRow.fromJson(Map<String, dynamic> j) => PersonReportRow(
        personId: '${j['person_id'] ?? j['id'] ?? ''}',
        businessId: '${j['business_id'] ?? ''}',
        fullName: j['full_name'] as String? ?? '',
        // The backend's report rows name the photo reference photo_id.
        photoEvidenceId: _photoId(j['photo_id'] ?? j['photo_evidence_id']),
        total: (j['total'] as num?)?.toInt() ?? 0,
        byType: {
          for (final e in ((j['by_type'] as Map?) ?? const {}).entries)
            '${e.key}': (e.value as num?)?.toInt() ?? 0,
        },
        firstAt: DateTime.tryParse('${j['first_at'] ?? ''}'),
        lastAt: DateTime.tryParse('${j['last_at'] ?? ''}'),
        dwell: j['dwell'] is Map
            ? DwellSummary.fromJson((j['dwell'] as Map).cast<String, dynamic>())
            : const DwellSummary(),
      );

  static String? _photoId(dynamic v) {
    final s = v as String?;
    return (s?.isEmpty ?? true) ? null : s;
  }

  @override
  List<Object?> get props => [
        personId, businessId, fullName, photoEvidenceId, total, byType, firstAt, lastAt, dwell,
      ];
}

/// Violations by people who are not in the registry, as ONE aggregate.
/// The backend cannot group unknown violations by appearance cluster —
/// violations carry no cluster reference (only dwell episodes do) — so
/// the report is honest about what it knows: how many, of which types.
/// They are listed so nothing hides: enrolling the person later links
/// their history to them.
class UnknownPersonsSummary extends Equatable {
  final int total;
  final Map<String, int> byType;

  const UnknownPersonsSummary({this.total = 0, this.byType = const {}});

  bool get isEmpty => total == 0;

  factory UnknownPersonsSummary.fromJson(Map<String, dynamic> j) => UnknownPersonsSummary(
        total: (j['total'] as num?)?.toInt() ?? 0,
        byType: {
          for (final e in ((j['by_type'] as Map?) ?? const {}).entries)
            '${e.key}': (e.value as num?)?.toInt() ?? 0,
        },
      );

  @override
  List<Object?> get props => [total, byType];
}

/// Dwell at the site's dwell doors by a person who is not enrolled yet,
/// grouped by the anonymous appearance cluster the coordinator followed.
/// When the person is enrolled and linked, these episodes join their
/// record (history follows the person).
class UnknownDwellRow extends Equatable {
  final String clusterRef;
  final int visits;
  final int totalSec;
  final int overThreshold;
  final int longestSec;

  const UnknownDwellRow({
    required this.clusterRef,
    this.visits = 0,
    this.totalSec = 0,
    this.overThreshold = 0,
    this.longestSec = 0,
  });

  factory UnknownDwellRow.fromJson(Map<String, dynamic> j) => UnknownDwellRow(
        clusterRef: '${j['cluster_ref'] ?? ''}',
        visits: (j['visits'] as num?)?.toInt() ?? 0,
        totalSec: (j['total_sec'] as num?)?.toInt() ?? 0,
        overThreshold: (j['over_threshold'] as num?)?.toInt() ?? 0,
        longestSec: (j['longest_sec'] as num?)?.toInt() ?? 0,
      );

  @override
  List<Object?> get props => [clusterRef, visits, totalSec, overThreshold, longestSec];
}

/// The monthly report for one site and one calendar month (`yyyy-MM`).
class MonthlyPersonReport extends Equatable {
  final String siteId;
  final String month;
  final List<PersonReportRow> rows;
  final UnknownPersonsSummary unknown;
  final List<UnknownDwellRow> unknownDwell;

  const MonthlyPersonReport({
    required this.siteId,
    required this.month,
    this.rows = const [],
    this.unknown = const UnknownPersonsSummary(),
    this.unknownDwell = const [],
  });

  int get totalViolations =>
      rows.fold<int>(0, (sum, r) => sum + r.total) + unknown.total;

  bool get hasUnknown => !unknown.isEmpty || unknownDwell.isNotEmpty;

  bool get isEmpty => rows.isEmpty && !hasUnknown;

  factory MonthlyPersonReport.fromJson(
    Map<String, dynamic> j, {
    required String siteId,
    required String month,
  }) =>
      MonthlyPersonReport(
        siteId: siteId,
        month: j['month'] as String? ?? month,
        rows: [
          for (final r in ((j['persons'] as List?) ?? const []))
            PersonReportRow.fromJson((r as Map).cast<String, dynamic>()),
        ],
        unknown: j['unknown'] is Map
            ? UnknownPersonsSummary.fromJson((j['unknown'] as Map).cast<String, dynamic>())
            : const UnknownPersonsSummary(),
        unknownDwell: [
          for (final r in ((j['unknown_dwell'] as List?) ?? const []))
            UnknownDwellRow.fromJson((r as Map).cast<String, dynamic>()),
        ],
      );

  @override
  List<Object?> get props => [siteId, month, rows, unknown, unknownDwell];
}
