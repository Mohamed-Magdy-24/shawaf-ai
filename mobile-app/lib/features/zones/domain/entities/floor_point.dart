import 'package:equatable/equatable.dart';

/// A point on the shared factory floor map, in metres.
///
/// This is the mobile mirror of `worker.zones_v2.geometry.Point`: zones and
/// doors live in floor coordinates, never in camera pixels, so every camera
/// that sees the same floor area enforces the same geometry. On the wire a
/// point is a JSON array `[x, y]`, exactly like the Python engine's tuples
/// (a `{x, y}` object is also accepted when parsing).
class FloorPoint extends Equatable {
  final double x;
  final double y;

  const FloorPoint(this.x, this.y);

  factory FloorPoint.fromJson(dynamic j) {
    if (j is List && j.length >= 2) {
      return FloorPoint((j[0] as num).toDouble(), (j[1] as num).toDouble());
    }
    if (j is Map) {
      return FloorPoint(
          (j['x'] as num).toDouble(), (j['y'] as num).toDouble());
    }
    throw FormatException('Invalid floor point: $j');
  }

  List<double> toJson() => [x, y];

  @override
  List<Object?> get props => [x, y];

  @override
  String toString() => '(${x.toStringAsFixed(2)}, ${y.toStringAsFixed(2)})';
}

/// A tripwire line on the floor plane, from [a] to [b], in metres.
/// Mirrors `worker.zones_v2.doors.LineSegment`.
class FloorLine extends Equatable {
  final FloorPoint a;
  final FloorPoint b;

  const FloorLine(this.a, this.b);

  factory FloorLine.fromJson(Map<String, dynamic> j) => FloorLine(
        FloorPoint.fromJson(j['a']),
        FloorPoint.fromJson(j['b']),
      );

  Map<String, dynamic> toJson() => {'a': a.toJson(), 'b': b.toJson()};

  FloorPoint get midpoint =>
      FloorPoint((a.x + b.x) / 2, (a.y + b.y) / 2);

  @override
  List<Object?> get props => [a, b];
}
