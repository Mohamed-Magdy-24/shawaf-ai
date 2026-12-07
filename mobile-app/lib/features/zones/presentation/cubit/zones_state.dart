import 'package:equatable/equatable.dart';

import '../../domain/entities/floor_map_data.dart';

abstract class ZonesState extends Equatable {
  const ZonesState();

  @override
  List<Object?> get props => [];
}

class ZonesInitial extends ZonesState {
  const ZonesInitial();
}

class ZonesLoading extends ZonesState {
  /// The last loaded floor map, kept so a refresh does not blank the map
  /// the operator is looking at.
  final FloorMapData? data;

  const ZonesLoading({this.data});

  @override
  List<Object?> get props => [data];
}

class ZonesLoaded extends ZonesState {
  final FloorMapData data;

  const ZonesLoaded(this.data);

  @override
  List<Object?> get props => [data];
}

class ZonesError extends ZonesState {
  final String message;

  const ZonesError(this.message);

  @override
  List<Object?> get props => [message];
}
