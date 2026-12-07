import 'package:equatable/equatable.dart';

/// Whether the counted bags for a SKU agree with what its sealed cartons imply.
/// A mismatch is an integrity alert state, never something the UI smooths over.
enum SkuReconciliation { reconciled, mismatch, unknown }

class ProductionWaste extends Equatable {
  final int? rawRejects;
  final int? packingRejects;
  final double? wastePercent;

  const ProductionWaste({this.rawRejects, this.packingRejects, this.wastePercent});

  factory ProductionWaste.fromJson(Map<String, dynamic> j) => ProductionWaste(
        rawRejects: (j['raw_rejects'] as num?)?.toInt(),
        packingRejects: (j['packing_rejects'] as num?)?.toInt(),
        wastePercent: (j['waste_percent'] as num?)?.toDouble(),
      );

  /// Total rejected pieces, when at least one reject stream was reported.
  int? get totalRejects => rawRejects == null && packingRejects == null
      ? null
      : (rawRejects ?? 0) + (packingRejects ?? 0);

  @override
  List<Object?> get props => [rawRejects, packingRejects, wastePercent];
}

/// One SKU's production line: cartons sealed, the bags counted in them, and the
/// bags those cartons should hold (cartons x bags-per-carton) per the counting
/// core's reconciliation rule.
class SkuProduction extends Equatable {
  final String sku;
  final int? bagsPerCarton;
  final int? cartons;
  final int? bagsCounted;
  final int? bagsExpected;

  /// The server's own reconciliation verdict ('ok', 'mismatch', ...), when sent.
  /// The numbers rule over it: see [reconciliation].
  final String? status;

  const SkuProduction({
    required this.sku,
    this.bagsPerCarton,
    this.cartons,
    this.bagsCounted,
    this.bagsExpected,
    this.status,
  });

  factory SkuProduction.fromJson(Map<String, dynamic> j) => SkuProduction(
        sku: j['sku'] as String? ?? '',
        bagsPerCarton: (j['bags_per_carton'] as num?)?.toInt(),
        cartons: (j['cartons'] as num?)?.toInt(),
        bagsCounted: (j['bags_counted'] as num?)?.toInt(),
        bagsExpected: (j['bags_expected'] as num?)?.toInt(),
        status: j['status'] as String?,
      );

  /// Bags the sealed cartons should hold: the server's figure when sent,
  /// otherwise cartons x bags-per-carton computed from the same payload.
  int? get expectedBags =>
      bagsExpected ??
      (cartons != null && bagsPerCarton != null ? cartons! * bagsPerCarton! : null);

  /// Counted minus expected, when both are known.
  int? get bagsDelta =>
      bagsCounted != null && expectedBags != null ? bagsCounted! - expectedBags! : null;

  /// The honest reconciliation state. When the counted and expected bag numbers
  /// are both known they decide it outright — a server 'ok' can never paper over
  /// numbers that disagree. Only when the numbers are incomplete does the
  /// server's own verdict apply, and only an explicit 'ok' reads as reconciled.
  SkuReconciliation get reconciliation {
    final expected = expectedBags;
    if (bagsCounted != null && expected != null) {
      return bagsCounted == expected
          ? SkuReconciliation.reconciled
          : SkuReconciliation.mismatch;
    }
    if (status == 'ok') return SkuReconciliation.reconciled;
    if (status == 'mismatch') return SkuReconciliation.mismatch;
    return SkuReconciliation.unknown;
  }

  @override
  List<Object?> get props => [sku, bagsPerCarton, cartons, bagsCounted, bagsExpected, status];
}

/// Shift production totals from the server: cartons sealed, bags packed and raw
/// cakes, the waste streams, per-SKU reconciliation and the recent rate.
/// Nothing here is simulated; every figure comes from the summary payload.
class ProductionSummary extends Equatable {
  final String? shiftLabel;
  final int? cartonsSealed;
  final int? bagsPacked;
  final int? rawCakes;
  final int? targetCartons;
  final ProductionWaste waste;
  final List<SkuProduction> skus;

  /// Recent production rate samples (cartons per minute), oldest first.
  final List<double> ratePerMinute;
  final String? updatedAt;

  const ProductionSummary({
    this.shiftLabel,
    this.cartonsSealed,
    this.bagsPacked,
    this.rawCakes,
    this.targetCartons,
    this.waste = const ProductionWaste(),
    this.skus = const [],
    this.ratePerMinute = const [],
    this.updatedAt,
  });

  factory ProductionSummary.fromJson(Map<String, dynamic> j) => ProductionSummary(
        shiftLabel: j['shift_label'] as String?,
        cartonsSealed: (j['cartons_sealed'] as num?)?.toInt(),
        bagsPacked: (j['bags_packed'] as num?)?.toInt(),
        rawCakes: (j['raw_cakes'] as num?)?.toInt(),
        targetCartons: (j['target_cartons'] as num?)?.toInt(),
        waste: j['waste'] is Map
            ? ProductionWaste.fromJson((j['waste'] as Map).cast<String, dynamic>())
            : const ProductionWaste(),
        skus: j['skus'] is List
            ? [
                for (final e in j['skus'] as List)
                  if (e is Map) SkuProduction.fromJson(e.cast<String, dynamic>()),
              ]
            : const [],
        ratePerMinute: j['rate_per_minute'] is List
            ? [
                for (final e in j['rate_per_minute'] as List)
                  if (e is num) e.toDouble(),
              ]
            : const [],
        updatedAt: j['updated_at'] as String?,
      );

  /// SKUs whose counted bags do not reconcile with their cartons.
  int get mismatchCount =>
      skus.where((s) => s.reconciliation == SkuReconciliation.mismatch).length;

  @override
  List<Object?> get props => [
        shiftLabel,
        cartonsSealed,
        bagsPacked,
        rawCakes,
        targetCartons,
        waste,
        skus,
        ratePerMinute,
        updatedAt,
      ];
}
