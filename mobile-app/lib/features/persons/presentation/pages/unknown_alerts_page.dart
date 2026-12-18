import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/unknown_alert.dart';
import '../cubit/unknown_alerts_cubit.dart';
import '../widgets/alert_evidence.dart';
import '../widgets/person_formatters.dart';
import '../widgets/resolve_alert_dialog.dart';

/// The unknown-person queue (spec ROLE_BASED_RULES §3.6, §6):
/// people the agent could not match to the registry, critical first,
/// each with evidence and the three resolutions — enroll, mark as
/// visit, dismiss. An alert accuses nobody; it waits for the
/// operator's decision. Resolved history stays viewable.
class UnknownAlertsPage extends StatefulWidget {
  const UnknownAlertsPage({super.key});

  @override
  State<UnknownAlertsPage> createState() => _UnknownAlertsPageState();
}

class _UnknownAlertsPageState extends State<UnknownAlertsPage> {
  String? _status = 'pending';
  String? _severity;
  String? _loadedKey;

  void _maybeLoad(String siteId) {
    final key = '$siteId/$_status/$_severity';
    if (_loadedKey == key) return;
    _loadedKey = key;
    context.read<UnknownAlertsCubit>().load(
          siteId,
          status: _status,
          severity: _severity,
        );
  }

  void _reload(String siteId) {
    _loadedKey = null;
    _maybeLoad(siteId);
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded) _maybeLoad(siteState.selectedSite.id);
      },
      child: BlocBuilder<SiteCubit, SiteState>(
        builder: (context, siteState) {
          if (siteState is! SiteLoaded) {
            return const Center(child: Text('Select a site first'));
          }
          final siteId = siteState.selectedSite.id;
          _maybeLoad(siteId);
          return BlocBuilder<UnknownAlertsCubit, UnknownAlertsState>(
            builder: (context, state) {
              final data = state is UnknownAlertsData ? state as UnknownAlertsData : null;
              final alerts = data?.alerts ?? const <UnknownAlert>[];
              final loading = state is UnknownAlertsInitial ||
                  state is UnknownAlertsLoading;
              final error = state is UnknownAlertsError ? state.message : null;
              final resolvingId =
                  state is UnknownAlertsLoaded ? state.resolvingId : null;
              return ListView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
                children: [
                  Row(children: [
                    Expanded(
                      child: Text('Unknown persons',
                          style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
                    ),
                    IconButton(
                      key: const Key('unknown-alerts-refresh'),
                      tooltip: 'Refresh',
                      onPressed: loading ? null : () => _reload(siteId),
                      icon: const Icon(AppIcons.refresh),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  Text(
                    'People the agent could not match to the registry. '
                    'They are not accused of anything — enroll them, mark a visit, '
                    'or dismiss the alert.',
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textSecondary),
                  ),
                  AppSpacing.vGap16,
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: [
                      for (final (label, value) in const [
                        ('Waiting', 'pending'),
                        ('Enrolled', 'enrolled'),
                        ('Visits', 'visit'),
                        ('Dismissed', 'dismissed'),
                        ('All', null),
                      ])
                        ChoiceChip(
                          key: Key('unknown-status-${value ?? 'all'}'),
                          label: Text(label),
                          selected: _status == value,
                          onSelected: (_) => setState(() {
                            _status = value;
                            _maybeLoad(siteId);
                          }),
                        ),
                      for (final (label, value) in const [
                        ('Critical', 'critical'),
                        ('Elevated', 'elevated'),
                        ('Routine', 'routine'),
                      ])
                        FilterChip(
                          key: Key('unknown-severity-$value'),
                          label: Text(label),
                          selected: _severity == value,
                          onSelected: (selected) => setState(() {
                            _severity = selected ? value : null;
                            _maybeLoad(siteId);
                          }),
                        ),
                    ],
                  ),
                  AppSpacing.vGap16,
                  if (error != null)
                    SoftCard(
                      padding: AppSpacing.p20,
                      child: Text(error,
                          key: const Key('unknown-alerts-error'),
                          style: AppTypography.bodyMedium
                              .copyWith(color: AppColors.textSecondary)),
                    )
                  else if (loading && alerts.isEmpty)
                    const LinearProgressIndicator()
                  else if (alerts.isEmpty)
                    SoftCard(
                      padding: AppSpacing.p20,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _status == 'pending'
                                ? 'No unknown people waiting'
                                : 'Nothing here',
                            style: AppTypography.titleMedium,
                          ),
                          AppSpacing.vGap6,
                          Text(
                            _status == 'pending'
                                ? 'Everyone seen has been recognised, or their alert '
                                    'has already been resolved.'
                                : 'No alerts match this filter.',
                            style: AppTypography.bodyMedium
                                .copyWith(color: AppColors.textSecondary),
                          ),
                        ],
                      ),
                    )
                  else
                    LayoutBuilder(builder: (context, constraints) {
                      final twoColumns =
                          constraints.maxWidth >= AppBreakpoints.medium;
                      final cards = [
                        for (final alert in alerts)
                          _AlertCard(
                            alert: alert,
                            siteId: siteId,
                            resolving: resolvingId == alert.id,
                          ),
                      ];
                      if (!twoColumns) {
                        return Column(children: [
                          for (final card in cards) ...[
                            card,
                            AppSpacing.vGap12,
                          ],
                        ]);
                      }
                      return Wrap(
                        spacing: AppSpacing.md,
                        runSpacing: AppSpacing.md,
                        children: [
                          for (final card in cards)
                            SizedBox(
                              width: (constraints.maxWidth - AppSpacing.md) / 2,
                              child: card,
                            ),
                        ],
                      );
                    }),
                  if (loading && alerts.isNotEmpty)
                    const Padding(
                      padding: AppSpacing.p12,
                      child: LinearProgressIndicator(),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _AlertCard extends StatelessWidget {
  final UnknownAlert alert;
  final String siteId;
  final bool resolving;

  const _AlertCard({
    required this.alert,
    required this.siteId,
    required this.resolving,
  });

  IconData get _severityIcon => switch (alert.severity) {
        'critical' => AppIcons.critical,
        'elevated' => AppIcons.warning,
        _ => AppIcons.info,
      };

  @override
  Widget build(BuildContext context) {
    final ppe = alert.ppeObservations.entries
        .where((e) => e.value == true || e.value is String)
        .map((e) => e.value is String
            ? '${violationTypeLabel(e.key)}: ${e.value}'
            : violationTypeLabel(e.key))
        .join(' · ');
    return SoftCard(
      key: Key('unknown-alert-${alert.id}'),
      padding: AppSpacing.p16,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(
            _severityIcon,
            size: AppSpacing.lg,
            color: alert.isCritical
                ? AppColors.violationMark
                : AppColors.textSecondary,
          ),
          AppSpacing.hGap8,
          Text(
            alertSeverityLabel(alert.severity),
            style: AppTypography.bodySmall.copyWith(fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          Text(
            alertStatusLabel(alert.status),
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
        ]),
        AppSpacing.vGap8,
        Text(alertCauseLabel(alert.identityStatus),
            style: AppTypography.titleMedium),
        AppSpacing.vGap4,
        Text(
          [
            if (alert.zoneName.isNotEmpty) alert.zoneName,
            if (alert.cameraName.isNotEmpty) alert.cameraName,
            formatDateTime(alert.lastSeenAt ?? alert.firstSeenAt),
            if (alert.sightingCount > 1) '${alert.sightingCount} sightings',
          ].join(' · '),
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
        if (ppe.isNotEmpty) ...[
          AppSpacing.vGap4,
          Text('Seen wearing: $ppe',
              style: AppTypography.bodySmall
                  .copyWith(color: AppColors.textSecondary)),
        ],
        AppSpacing.vGap12,
        AlertEvidence(siteId: siteId, alert: alert),
        if (alert.isPending) ...[
          AppSpacing.vGap12,
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              key: Key('unknown-resolve-${alert.id}'),
              onPressed: resolving
                  ? null
                  : () => showResolveAlertDialog(context, alert: alert),
              icon: const Icon(AppIcons.factCheck),
              label: Text(resolving ? 'Working…' : 'Resolve'),
            ),
          ),
        ] else ...[
          AppSpacing.vGap12,
          Text(
            [
              alertStatusLabel(alert.status),
              if (alert.dismissReason != null) alert.dismissReason!,
              if (alert.resolvedAt != null) formatDateTime(alert.resolvedAt),
            ].join(' · '),
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
        ],
      ]),
    );
  }
}
