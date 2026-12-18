import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/charts.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/production_summary.dart';
import '../cubit/production_cubit.dart';

/// Shift production board: cartons sealed, bags packed and raw cakes, the waste
/// streams, and per-SKU bag reconciliation (counted bags against cartons x
/// bags-per-carton). Nothing is simulated; if the server cannot answer, the
/// page says so, and a SKU whose numbers disagree is shown as a mismatch —
/// the counted figure is never silently adjusted to match.
class ProductionPage extends StatelessWidget {
  const ProductionPage({super.key});

  static String _num(int? value) =>
      value == null ? '—' : NumberFormat.decimalPattern().format(value);

  Widget _stat(String label, String value, {String? note, Key? key}) => SoftCard(
        key: key,
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          width: 200,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value, style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
            const SizedBox(height: 4),
            Text(label, style: AppTypography.titleSmall),
            if (note != null) ...[
              const SizedBox(height: 4),
              Text(note, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            ],
          ]),
        ),
      );

  Widget _skuRow(SkuProduction sku) {
    final (icon, label) = switch (sku.reconciliation) {
      SkuReconciliation.reconciled => (AppIcons.success, 'Reconciled'),
      SkuReconciliation.mismatch => (AppIcons.warningOutlined, 'Mismatch'),
      SkuReconciliation.unknown => (AppIcons.help, 'Not reported'),
    };
    final delta = sku.bagsDelta;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(sku.sku, style: AppTypography.titleSmall),
            const SizedBox(height: 4),
            Text('${_num(sku.cartons)} cartons × ${_num(sku.bagsPerCarton)} bags',
                style: AppTypography.tabularMonoSmall),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('${_num(sku.bagsCounted)} / ${_num(sku.expectedBags)} bags',
              style: AppTypography.tabularMono),
          const SizedBox(height: 4),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 14, color: AppColors.textSecondary),
            const SizedBox(width: 4),
            Text(label, style: AppTypography.labelSmall),
            if (delta != null && delta != 0) ...[
              const SizedBox(width: 6),
              Text('(${delta > 0 ? '+' : ''}$delta)', style: AppTypography.tabularMonoSmall),
            ],
          ]),
        ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<ProductionCubit>().state;
    if (state is ProductionInitial) {
      context.read<ProductionCubit>().load();
    }
    final loading = state is ProductionInitial || state is ProductionLoading;
    ProductionSummary? d;
    if (state is ProductionLoaded) d = state.summary;
    if (state is ProductionLoading) d = state.summary;
    final error = state is ProductionError ? state.message : null;
    final waste = d?.waste;
    final updated = d?.updatedAt == null ? null : DateTime.tryParse(d!.updatedAt!);
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      children: [
        Row(children: [
          Expanded(child: Text('Production', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize))),
          IconButton(key: const Key('production-refresh'), tooltip: 'Refresh', onPressed: loading ? null : () => context.read<ProductionCubit>().load(), icon: const Icon(AppIcons.refresh)),
        ]),
        const SizedBox(height: 6),
        Text(
            d?.shiftLabel != null
                ? '${d!.shiftLabel} — production totals, waste and bag reconciliation, read from the server.'
                : 'Shift production totals, waste and bag reconciliation, read from the server.',
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
        if (updated != null) ...[
          const SizedBox(height: 4),
          Text('Updated ${DateFormat('MMM d, HH:mm').format(updated.toLocal())}',
              style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        ],
        const SizedBox(height: 16),
        if (error != null)
          SoftCard(padding: const EdgeInsets.all(20), child: Text(error, key: const Key('production-error'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)))
        else if (d == null)
          const LinearProgressIndicator()
        else ...[
          Wrap(spacing: 16, runSpacing: 16, children: [
            _stat('Cartons sealed', _num(d.cartonsSealed),
                key: const Key('prod-cartons-sealed'),
                note: d.targetCartons == null ? null : 'Target ${_num(d.targetCartons)} this shift'),
            _stat('Bags packed', _num(d.bagsPacked), key: const Key('prod-bags-packed')),
            _stat('Raw cakes', _num(d.rawCakes), key: const Key('prod-raw-cakes'), note: 'Before packing'),
            _stat('Waste', waste?.wastePercent == null ? '—' : '${waste!.wastePercent!.toStringAsFixed(2)}%',
                key: const Key('prod-waste-percent'),
                note: waste?.totalRejects == null ? null : '${_num(waste!.totalRejects)} rejected pieces'),
          ]),
          if (d.targetCartons != null && d.targetCartons! > 0 && d.cartonsSealed != null) ...[
            const SizedBox(height: 16),
            SoftCard(
              padding: const EdgeInsets.all(22),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Shift target', style: AppTypography.titleLarge),
                const SizedBox(height: 8),
                Text('${_num(d.cartonsSealed)} of ${_num(d.targetCartons)} cartons sealed',
                    style: AppTypography.tabularMono),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: (d.cartonsSealed! / d.targetCartons!).clamp(0.0, 1.0),
                  color: AppColors.ink,
                  backgroundColor: AppColors.pillInactiveBg,
                ),
              ]),
            ),
          ],
          if (d.ratePerMinute.length >= 2) ...[
            const SizedBox(height: 16),
            SoftCard(
              padding: const EdgeInsets.all(22),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Cartons per minute', style: AppTypography.titleLarge),
                const SizedBox(height: 12),
                LineAreaChart(
                  values: d.ratePerMinute,
                  labels: List.filled(d.ratePerMinute.length, ''),
                  height: 120,
                  format: (v) => v.toStringAsFixed(0),
                ),
              ]),
            ),
          ],
          const SizedBox(height: 16),
          SoftCard(
            padding: const EdgeInsets.all(22),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Bags reconciliation by SKU', style: AppTypography.titleLarge),
              const SizedBox(height: 8),
              Text(
                  'Counted bags against the bags each carton should hold (cartons × bags per carton). A mismatch is an integrity alert: the counted figure is shown as counted, never adjusted.',
                  style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              if (d.mismatchCount > 0) ...[
                const SizedBox(height: 12),
                Row(children: [
                  Icon(AppIcons.warningOutlined, size: 18, color: AppColors.crimson),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(
                          d.mismatchCount == 1
                              ? '1 SKU does not reconcile'
                              : '${d.mismatchCount} SKUs do not reconcile',
                          style: AppTypography.titleSmall)),
                ]),
              ],
              const SizedBox(height: 8),
              if (d.skus.isEmpty)
                Text('No SKU counts were reported for this shift.',
                    style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary))
              else
                for (var i = 0; i < d.skus.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: AppColors.borderSubtle),
                  _skuRow(d.skus[i]),
                ],
            ]),
          ),
          const SizedBox(height: 16),
          SoftCard(
            padding: const EdgeInsets.all(22),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Waste by stage', style: AppTypography.titleLarge),
              const SizedBox(height: 8),
              Text('Rejected pieces by stage, as counted on the line.',
                  style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: 16),
              Wrap(spacing: 16, runSpacing: 16, children: [
                _stat('Raw rejects', _num(waste?.rawRejects), key: const Key('prod-raw-rejects'), note: 'Cakes rejected before packing'),
                _stat('Packing rejects', _num(waste?.packingRejects), key: const Key('prod-packing-rejects'), note: 'Rejected at the packing stage'),
                _stat('Total rejected', _num(waste?.totalRejects), key: const Key('prod-total-rejects')),
              ]),
            ]),
          ),
        ],
        if (loading && d != null) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
      ],
    );
  }
}
