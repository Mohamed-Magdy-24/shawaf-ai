import 'package:equatable/equatable.dart';
import '../../domain/entities/person.dart';

abstract class PersonsState extends Equatable {
  const PersonsState();

  @override
  List<Object?> get props => [];
}

class PersonsInitial extends PersonsState {
  const PersonsInitial();
}

class PersonsLoading extends PersonsState {
  /// The last loaded registry, kept so a refresh does not blank the list
  /// it already showed.
  final String? siteId;
  final List<Person> persons;

  const PersonsLoading({this.siteId, this.persons = const []});

  @override
  List<Object?> get props => [siteId, persons];
}

class PersonsLoaded extends PersonsState {
  final String siteId;
  final List<Person> persons;

  const PersonsLoaded(this.siteId, this.persons);

  @override
  List<Object?> get props => [siteId, persons];
}

class PersonsError extends PersonsState {
  final String message;

  const PersonsError(this.message);

  @override
  List<Object?> get props => [message];
}
