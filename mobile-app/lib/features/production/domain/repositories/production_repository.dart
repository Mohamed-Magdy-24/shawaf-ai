import '../entities/production_summary.dart';

abstract class IProductionRepository {
  /// Shift production totals, waste streams and per-SKU bag reconciliation, read from the server.
  Future<ProductionSummary> getProductionSummary();
}
