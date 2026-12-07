import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/production/domain/entities/production_summary.dart';
import 'package:shawaf_ai_mobile/features/production/domain/repositories/production_repository.dart';
import 'package:shawaf_ai_mobile/features/production/presentation/cubit/production_cubit.dart';

class _FakeProductionRepository implements IProductionRepository {
  bool deny = false;

  @override
  Future<ProductionSummary> getProductionSummary() async {
    if (deny) throw Exception('404');
    return ProductionSummary.fromJson(const {
      'shift_label': 'Shift A',
      'cartons_sealed': 812,
      'bags_packed': 32460,
      'raw_cakes': 33100,
      'target_cartons': 1000,
      'waste': {'raw_rejects': 210, 'packing_rejects': 130, 'waste_percent': 1.03},
      'skus': [
        {
          'sku': 'Beef 70 g',
          'bags_per_carton': 40,
          'cartons': 500,
          'bags_counted': 20000,
          'bags_expected': 20000,
          'status': 'ok',
        },
        {
          'sku': 'Supermi 56 g',
          'bags_per_carton': 48,
          'cartons': 260,
          'bags_counted': 12460,
          'bags_expected': 12480,
          'status': 'ok',
        },
      ],
      'rate_per_minute': [11.0, 12.5, 12.0],
      'updated_at': '2026-12-07T10:15:00Z',
    });
  }
}

void main() {
  group('ProductionCubit', () {
    test('load emits ProductionLoaded with the server totals', () async {
      final cubit = ProductionCubit(repository: _FakeProductionRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<ProductionInitial>());
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<ProductionLoaded>());
      final summary = (state as ProductionLoaded).summary;
      expect(summary.cartonsSealed, 812);
      expect(summary.bagsPacked, 32460);
      expect(summary.rawCakes, 33100);
      expect(summary.waste.rawRejects, 210);
      expect(summary.waste.packingRejects, 130);
      expect(summary.waste.totalRejects, 340);
      expect(summary.skus.length, 2);
    });

    test('a SKU whose counted bags disagree with its cartons is a mismatch, even when the server says ok', () async {
      final cubit = ProductionCubit(repository: _FakeProductionRepository());
      addTearDown(cubit.close);
      await cubit.load();
      final summary = (cubit.state as ProductionLoaded).summary;
      expect(summary.skus[0].reconciliation, SkuReconciliation.reconciled);
      expect(summary.skus[1].reconciliation, SkuReconciliation.mismatch);
      expect(summary.skus[1].bagsDelta, -20);
      expect(summary.mismatchCount, 1);
    });

    test('load failure emits ProductionError with the page message, not zeros', () async {
      final cubit = ProductionCubit(repository: _FakeProductionRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<ProductionError>());
      expect((state as ProductionError).message, contains('Production data could not be loaded'));
    });

    test('refresh keeps the loaded summary visible while loading', () async {
      final cubit = ProductionCubit(repository: _FakeProductionRepository());
      addTearDown(cubit.close);
      await cubit.load();
      final pending = cubit.load();
      final loading = cubit.state;
      expect(loading, isA<ProductionLoading>());
      expect((loading as ProductionLoading).summary?.cartonsSealed, 812);
      await pending;
      expect(cubit.state, isA<ProductionLoaded>());
    });
  });
}
