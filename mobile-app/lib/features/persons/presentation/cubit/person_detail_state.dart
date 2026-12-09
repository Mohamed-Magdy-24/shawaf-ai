import 'package:equatable/equatable.dart';
import '../../domain/entities/person_detail.dart';

abstract class PersonDetailState extends Equatable {
  const PersonDetailState();

  @override
  List<Object?> get props => [];
}

class PersonDetailInitial extends PersonDetailState {
  const PersonDetailInitial();
}

class PersonDetailLoading extends PersonDetailState {
  /// The last loaded detail, kept so a refresh does not blank the record
  /// it already showed.
  final PersonDetail? detail;

  const PersonDetailLoading({this.detail});

  @override
  List<Object?> get props => [detail];
}

class PersonDetailLoaded extends PersonDetailState {
  final PersonDetail detail;

  const PersonDetailLoaded(this.detail);

  @override
  List<Object?> get props => [detail];
}

class PersonDetailError extends PersonDetailState {
  final String message;

  const PersonDetailError(this.message);

  @override
  List<Object?> get props => [message];
}
