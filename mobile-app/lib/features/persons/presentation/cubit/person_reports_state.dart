import 'package:equatable/equatable.dart';
import '../../domain/entities/person_report.dart';

abstract class PersonReportsState extends Equatable {
  const PersonReportsState();

  @override
  List<Object?> get props => [];
}

class PersonReportsInitial extends PersonReportsState {
  const PersonReportsInitial();
}

class PersonReportsLoading extends PersonReportsState {
  /// The last loaded report, kept so changing the month does not blank
  /// the table it already showed.
  final MonthlyPersonReport? report;

  const PersonReportsLoading({this.report});

  @override
  List<Object?> get props => [report];
}

class PersonReportsLoaded extends PersonReportsState {
  final MonthlyPersonReport report;

  /// An Excel export is being generated/downloaded.
  final bool exporting;

  const PersonReportsLoaded(this.report, {this.exporting = false});

  @override
  List<Object?> get props => [report, exporting];
}

class PersonReportsError extends PersonReportsState {
  final String message;

  const PersonReportsError(this.message);

  @override
  List<Object?> get props => [message];
}
