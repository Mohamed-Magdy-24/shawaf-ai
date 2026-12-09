import 'package:equatable/equatable.dart';

import '../../../../models/models.dart';
import 'dwell_episode.dart';
import 'person.dart';

/// Everything the person detail screen renders for one registry person:
/// the profile, every violation attributed to them, and their dwell
/// history. Loaded together so the screen never shows a profile whose
/// violations belong to a different read.
class PersonDetail extends Equatable {
  final Person person;
  final List<SurveillanceEvent> violations;
  final PersonDwell dwell;

  const PersonDetail({
    required this.person,
    this.violations = const [],
    this.dwell = const PersonDwell(),
  });

  PersonDetail copyWith({List<SurveillanceEvent>? violations}) => PersonDetail(
        person: person,
        violations: violations ?? this.violations,
        dwell: dwell,
      );

  @override
  List<Object?> get props => [person, violations, dwell];
}
