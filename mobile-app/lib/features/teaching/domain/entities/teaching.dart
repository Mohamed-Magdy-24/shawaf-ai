import 'package:equatable/equatable.dart';

/// One operator-defined class Shawaf can be taught: a thing, a violation
/// state, or a countable. Mirrors ports.TeachingClass on the server.
class TeachingClass extends Equatable {
  final String id;
  final String slug;
  final String displayName;
  final String kind; // object | violation | count
  final String definition;
  final String countsWhen;
  final String doesNotCount;
  final List<String> synonyms;
  final bool safety;
  final String status; // draft | active | archived

  const TeachingClass({
    required this.id,
    required this.slug,
    required this.displayName,
    this.kind = 'object',
    this.definition = '',
    this.countsWhen = '',
    this.doesNotCount = '',
    this.synonyms = const [],
    this.safety = false,
    this.status = 'draft',
  });

  factory TeachingClass.fromJson(Map<String, dynamic> j) => TeachingClass(
    id: '${j['id'] ?? ''}',
    slug: '${j['slug'] ?? ''}',
    displayName: '${j['display_name'] ?? ''}',
    kind: '${j['kind'] ?? 'object'}',
    definition: '${j['definition'] ?? ''}',
    countsWhen: '${j['counts_when'] ?? ''}',
    doesNotCount: '${j['does_not_count'] ?? ''}',
    synonyms: [for (final s in (j['synonyms'] as List? ?? const [])) '$s'],
    safety: j['safety'] == true,
    status: '${j['status'] ?? 'draft'}',
  );

  Map<String, dynamic> toJson() => {
    if (slug.isNotEmpty) 'slug': slug,
    'display_name': displayName,
    'kind': kind,
    'definition': definition,
    'counts_when': countsWhen,
    'does_not_count': doesNotCount,
    'synonyms': synonyms,
    'safety': safety,
    'status': status,
  };

  @override
  List<Object?> get props => [id, slug, displayName, kind, status, safety];
}

/// One labelled example photo. Split is the assignment that matters:
/// train teaches, gold only judges, unassigned waits.
class TeachingExample extends Equatable {
  final String id;
  final String classId;
  final String source;
  final String mediaPath;
  final int boxCount;
  final String split; // unassigned | train | gold
  final String status; // pending | approved | rejected
  final String note;

  const TeachingExample({
    required this.id,
    required this.classId,
    this.source = 'upload',
    this.mediaPath = '',
    this.boxCount = 0,
    this.split = 'unassigned',
    this.status = 'pending',
    this.note = '',
  });

  factory TeachingExample.fromJson(Map<String, dynamic> j) => TeachingExample(
    id: '${j['id'] ?? ''}',
    classId: '${j['class_id'] ?? ''}',
    source: '${j['source'] ?? 'upload'}',
    mediaPath: '${j['media_path'] ?? ''}',
    boxCount: (j['boxes'] as List? ?? const []).length,
    split: '${j['split'] ?? 'unassigned'}',
    status: '${j['status'] ?? 'pending'}',
    note: '${j['note'] ?? ''}',
  );

  @override
  List<Object?> get props => [id, classId, split, status];
}

/// Where a taught class applies and what happens when it is seen.
class ClassAssignment extends Equatable {
  final String id;
  final String classId;
  final String targetKind; // zone | camera | site
  final String targetId;
  final String action; // watch | count | violation | ignore
  final String severity;
  final bool enabled;

  const ClassAssignment({
    required this.id,
    required this.classId,
    required this.targetKind,
    this.targetId = '',
    required this.action,
    this.severity = 'routine',
    this.enabled = true,
  });

  factory ClassAssignment.fromJson(Map<String, dynamic> j) => ClassAssignment(
    id: '${j['id'] ?? ''}',
    classId: '${j['class_id'] ?? ''}',
    targetKind: '${j['target_kind'] ?? 'site'}',
    targetId: '${j['target_id'] ?? ''}',
    action: '${j['action'] ?? 'watch'}',
    severity: '${j['severity'] ?? 'routine'}',
    enabled: j['enabled'] != false,
  );

  @override
  List<Object?> get props => [
    id,
    classId,
    targetKind,
    targetId,
    action,
    enabled,
  ];
}

/// Per-class evidence counts against the retrain threshold.
class ClassReadiness extends Equatable {
  final String classId;
  final int approvedTrain;
  final int approvedGold;
  final int pending;
  final int trainNeeded;
  final int goldNeeded;
  final bool ready;

  const ClassReadiness({
    required this.classId,
    this.approvedTrain = 0,
    this.approvedGold = 0,
    this.pending = 0,
    this.trainNeeded = 0,
    this.goldNeeded = 0,
    this.ready = false,
  });

  factory ClassReadiness.fromJson(Map<String, dynamic> j) => ClassReadiness(
    classId: '${j['class_id'] ?? ''}',
    approvedTrain: (j['approved_train'] as num?)?.toInt() ?? 0,
    approvedGold: (j['approved_gold'] as num?)?.toInt() ?? 0,
    pending: (j['pending'] as num?)?.toInt() ?? 0,
    trainNeeded: (j['train_needed'] as num?)?.toInt() ?? 0,
    goldNeeded: (j['gold_needed'] as num?)?.toInt() ?? 0,
    ready: j['ready'] == true,
  );

  @override
  List<Object?> get props => [
    classId,
    approvedTrain,
    approvedGold,
    pending,
    ready,
  ];
}
