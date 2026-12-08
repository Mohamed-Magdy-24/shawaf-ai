import 'package:equatable/equatable.dart';
import '../../../../models/models.dart';

abstract class AlertInboxState extends Equatable {
  const AlertInboxState();

  @override
  List<Object?> get props => [];
}

class AlertInboxInitial extends AlertInboxState {
  const AlertInboxInitial();
}

class AlertInboxLoading extends AlertInboxState {
  const AlertInboxLoading();
}

class AlertInboxLoaded extends AlertInboxState {
  final List<SurveillanceEvent> alerts;

  const AlertInboxLoaded(this.alerts);

  @override
  List<Object?> get props => [alerts];
}

class AlertInboxEmpty extends AlertInboxState {
  const AlertInboxEmpty();
}

class AlertInboxError extends AlertInboxState {
  final String message;

  const AlertInboxError(this.message);

  @override
  List<Object?> get props => [message];
}

class AlertInboxDegradedOffline extends AlertInboxState {
  final List<SurveillanceEvent> cachedAlerts;
  final String error;

  const AlertInboxDegradedOffline({
    required this.cachedAlerts,
    required this.error,
  });

  @override
  List<Object?> get props => [cachedAlerts, error];
}

/// What the shell and the pages need from the inbox state without caring which state it is in.
extension AlertInboxStateView on AlertInboxState {
  List<SurveillanceEvent> get visibleAlerts => switch (this) {
        AlertInboxLoaded(:final alerts) => alerts,
        AlertInboxDegradedOffline(:final cachedAlerts) => cachedAlerts,
        _ => const [],
      };

  /// Violations nobody has acted on yet: the number on the top bar and in notifications.
  int get newCount => visibleAlerts.where((a) => a.state.toUpperCase() == 'NEW').length;

  /// The visible alerts grouped by camera id, each group in inbox order.
  /// Derived in one pass so a page rendering per-camera slices (the
  /// cameras page) reads its slice from the map instead of re-filtering
  /// the whole inbox once per camera on every rebuild — that was
  /// O(cameras × alerts) per build, twice over (card and drawer closure).
  Map<String, List<SurveillanceEvent>> get alertsByCameraId {
    final grouped = <String, List<SurveillanceEvent>>{};
    for (final alert in visibleAlerts) {
      grouped.putIfAbsent(alert.cameraId, () => []).add(alert);
    }
    return grouped;
  }
}
