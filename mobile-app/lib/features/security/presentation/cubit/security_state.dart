import 'package:equatable/equatable.dart';
import '../../domain/entities/security_summary.dart';

abstract class SecurityState extends Equatable {
  const SecurityState();

  @override
  List<Object?> get props => [];
}

class SecurityInitial extends SecurityState {
  const SecurityInitial();
}

class SecurityLoading extends SecurityState {
  /// The last loaded summary, kept so a refresh does not blank the counters it already showed.
  final SecuritySummary? summary;

  const SecurityLoading({this.summary});

  @override
  List<Object?> get props => [summary];
}

class SecurityLoaded extends SecurityState {
  final SecuritySummary summary;

  const SecurityLoaded(this.summary);

  @override
  List<Object?> get props => [summary];
}

class SecurityError extends SecurityState {
  final String message;

  const SecurityError(this.message);

  @override
  List<Object?> get props => [message];
}
