import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_effects.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/degraded_banner.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../core/widgets/severity_badge.dart';
import '../../../../core/widgets/refresh_icon_button.dart';
import '../../../../core/widgets/shimmer_skeleton.dart';
import '../../../../models/models.dart';
import '../../../../services/api_service.dart';
import '../../../employees/presentation/pages/person_profile_page.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../sites/presentation/widgets/site_error_view.dart';
import '../cubit/alert_inbox_cubit.dart';

/// Violations & Incidents Inbox: Light B2B SaaS Planner design language.
/// - Filter bar with black pills for active filter, muted gray pills for inactive.
/// - Table with light styled rows, subtle 1px dividers, and status pills
///   (black pill for active/new, muted gray for resolved/acknowledged).
class InboxPage extends StatefulWidget {
  /// When set, these violations are listed instead of the inbox (the day chosen on the Reports page).
  final List<SurveillanceEvent>? events;
  const InboxPage({super.key, this.events});

  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  String _selectedSeverity = 'ALL';
  bool _isExporting = false;

  Future<void> _exportFile(Site site, String format) async {
    setState(() => _isExporting = true);
    try {
      final apiService = sl.isRegistered<ApiService>() ? sl<ApiService>() : ApiService();
      final bytes = await apiService.downloadReportExport(site.id, format);
      final filename = 'violations_${site.code.toLowerCase()}_${DateFormat("yyyyMMdd_HHmmss").format(DateTime.now().toUtc())}.$format';
      final savedPath = await apiService.saveExportFile(filename, bytes);

      if (mounted) {
        setState(() => _isExporting = false);
        AppToast.show(context, 'Export downloaded (${(bytes.length / 1024).toStringAsFixed(1)} KB): $savedPath', icon: AppIcons.success, duration: const Duration(seconds: 4));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isExporting = false);
        AppToast.show(context, 'Export failed. Check your connection and permissions, then retry.', icon: AppIcons.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        if (siteState is SiteInitial) {
          context.read<SiteCubit>().loadSites();
          return Center(child: CircularProgressIndicator(color: AppColors.primary));
        }

        if (siteState is SiteError) {
          return SiteErrorView(state: siteState);
        }

        if (siteState is! SiteLoaded) {
          return Center(child: CircularProgressIndicator(color: AppColors.primary));
        }

        final currentSite = siteState.selectedSite;

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: BlocBuilder<AlertInboxCubit, AlertInboxState>(
            builder: (context, alertState) {
              if (alertState is AlertInboxInitial || alertState is AlertInboxLoading) {
                return ListView.builder(
                  padding: AppSpacing.p20,
                  itemCount: 5,
                  itemBuilder: (_, __) => const ShimmerSkeletonCard(),
                );
              }

              if (alertState is AlertInboxError) {
                return ErrorStateView(
                  errorMessage: alertState.message,
                  onRetry: () => context.read<AlertInboxCubit>().loadAlerts(currentSite.id),
                );
              }

              List<SurveillanceEvent> allAlerts = [];
              String? degradedError;

              if (alertState is AlertInboxLoaded) {
                allAlerts = alertState.alerts;
              } else if (alertState is AlertInboxDegradedOffline) {
                allAlerts = alertState.cachedAlerts;
                degradedError = alertState.error;
              }

              if (widget.events != null) allAlerts = widget.events!;
              final filteredAlerts = _selectedSeverity == 'ALL'
                  ? allAlerts
                  : allAlerts.where((a) => a.severity.toUpperCase() == _selectedSeverity).toList();

              return SingleChildScrollView(
                padding: AppSpacing.p20,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: Reveal.stagger([
                    if (degradedError != null) ...[
                      DegradedBanner(
                        message: degradedError,
                        onRetry: () => context.read<AlertInboxCubit>().loadAlerts(currentSite.id),
                      ),
                      AppSpacing.vGap16,
                    ],
                    _buildHeader(context, currentSite),
                    AppSpacing.vGap16,
                    _buildFilterBar(allAlerts),
                    AppSpacing.vGap16,
                    filteredAlerts.isEmpty
                        ? EmptyStateView(
                            icon: AppIcons.verifiedUser,
                            title: 'No violations recorded',
                            description: 'There are no stored violations for ${currentSite.code}. This does not confirm that its cameras are online.',
                            actionLabel: 'Refresh',
                            onAction: () => context.read<AlertInboxCubit>().loadAlerts(currentSite.id),
                          )
                        : _buildTable(context, filteredAlerts),
                  ]),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, Site site) {
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('All records', style: AppTypography.titleLarge),
            AppSpacing.hGap8,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.pillActiveBg,
                borderRadius: AppSpacing.roundedFull,
              ),
              child: Text(
                site.code,
                style: AppTypography.tabularMonoSmall.copyWith(
                  color: AppColors.pillActiveFg,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        AppSpacing.vGap4,
        Text(
          'Every violation with its review state. Export the list as CSV or Excel.',
          style: AppTypography.bodySmall,
        ),
      ],
    );
    final actions = Row(
      children: [
        OutlinedButton.icon(
          icon: Icon(AppIcons.download, size: 14, color: AppColors.textPrimary),
          label: Text('Export CSV', style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textPrimary)),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppColors.textPrimary,
            backgroundColor: AppColors.surface,
            side: BorderSide(color: AppColors.border),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
          ),
          onPressed: _isExporting ? null : () => _exportFile(site, 'csv'),
        ),
        AppSpacing.hGap8,
        ElevatedButton.icon(
          icon: Icon(AppIcons.tableView, size: 14, color: AppColors.primaryTextOn),
          label: Text('Export Excel', style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.primaryTextOn)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: AppColors.primaryTextOn,
            disabledBackgroundColor: AppColors.primary.withValues(alpha: AppColors.disabledFillAlpha),
            disabledForegroundColor: AppColors.primaryTextOn,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
          ),
          onPressed: _isExporting ? null : () => _exportFile(site, 'xlsx'),
        ),
        AppSpacing.hGap8,
        RefreshIconButton(
          color: AppColors.textMuted,
          tooltip: 'Refresh Alerts',
          onRefresh: () => context.read<AlertInboxCubit>().loadAlerts(site.id),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < AppBreakpoints.compact) {
          // Phone widths: the actions drop under the title (and scroll
          // sideways if they still do not fit) instead of squeezing the
          // title to nothing.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title,
              AppSpacing.vGap12,
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: actions,
              ),
            ],
          );
        }
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(child: title),
            AppSpacing.hGap16,
            actions,
          ],
        );
      },
    );
  }
  Widget _buildFilterBar(List<SurveillanceEvent> loaded) {
    // Filter chips come from the severities present in the loaded alerts, not a fixed list.
    final present = loaded.map((a) => a.severity.toUpperCase()).where((s) => s.isNotEmpty).toSet().toList()..sort();
    final severities = ['ALL', ...present];
    String label(String s) => s.isEmpty
        ? s
        : s[0].toUpperCase() + s.substring(1).toLowerCase();
    return Row(
      children: severities.map((sev) {
        final isSelected = _selectedSeverity == sev;
        return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => setState(() => _selectedSeverity = sev),
              borderRadius: AppSpacing.roundedFull,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: isSelected ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                  borderRadius: AppSpacing.roundedFull,
                  border: Border.all(
                    color: isSelected ? AppColors.pillActiveBg : AppColors.border,
                  ),
                ),
                child: Text(
                  label(sev),
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: isSelected ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildTable(BuildContext context, List<SurveillanceEvent> alerts) {
    final table = AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Table Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            decoration: BoxDecoration(
              color: AppColors.elevated,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
              border: Border(bottom: BorderSide(color: AppColors.borderline)),
            ),
            child: Row(
              children: [
                Expanded(flex: 2, child: Text('Severity', style: _headerStyle)),
                Expanded(flex: 3, child: Text('Event and zone', style: _headerStyle)),
                Expanded(flex: 2, child: Text('Person ID', style: _headerStyle)),
                Expanded(flex: 2, child: Text('Camera', style: _headerStyle)),
                Expanded(flex: 2, child: Text('Status', style: _headerStyle)),
                Expanded(flex: 2, child: Text('Time (UTC)', style: _headerStyle)),
                SizedBox(width: 70, child: Text('Action', style: _headerStyle, textAlign: TextAlign.right)),
              ],
            ),
          ),
          // Rows
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: alerts.length,
            separatorBuilder: (_, __) => Divider(height: 1, color: AppColors.borderline),
            itemBuilder: (context, index) {
              final a = alerts[index];
              final timeStr =
                  '${a.occurredAt.hour.toString().padLeft(2, '0')}:${a.occurredAt.minute.toString().padLeft(2, '0')}:${a.occurredAt.second.toString().padLeft(2, '0')}';
              final isNew = a.state.toUpperCase() == 'NEW';
              final isAck = a.state.toUpperCase() == 'ACKNOWLEDGED';

              return InkWell(
                onTap: () => context.push('/alerts/${a.id}', extra: a),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SeverityBadge(severity: a.severity),
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text(
                          a.label,
                          style: AppTypography.titleSmall.copyWith(fontSize: 12.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: InkWell(
                          onTap: () {
                            final isIdentified = a.employeeId != null &&
                                a.employeeId!.isNotEmpty &&
                                a.employeeId != 'unidentified';
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => PersonProfilePage(
                                  personId: isIdentified ? a.employeeId! : 'unidentified',
                                  fullName: isIdentified ? (a.employeeName ?? 'Identified Personnel') : 'Unidentified Worker',
                                ),
                              ),
                            );
                          },
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: AppColors.canvas,
                                  borderRadius: AppSpacing.roundedFull,
                                  border: Border.all(color: AppColors.borderline),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(AppIcons.person, size: 12, color: AppColors.cobalt),
                                    AppSpacing.hGap4,
                                    Text(
                                      a.employeeId ?? 'unidentified',
                                      style: AppTypography.tabularMonoSmall.copyWith(
                                        fontSize: 10,
                                        color: AppColors.cobalt,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          a.cameraId,
                          style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textMuted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      // Status Pills: Black pill for active/new, muted gray for resolved/acknowledged
                      Expanded(
                        flex: 2,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: isNew
                                  ? AppColors.pillActiveBg
                                  : (isAck ? AppColors.pillInactiveBg : AppColors.successGlow),
                              borderRadius: AppSpacing.roundedFull,
                              border: Border.all(
                                color: isNew ? AppColors.pillActiveBg : AppColors.border,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              a.state.isEmpty
                                  ? a.state
                                  : a.state[0].toUpperCase() +
                                      a.state.substring(1).toLowerCase(),
                              style: AppTypography.tabularMonoSmall.copyWith(
                                fontSize: 9.5,
                                color: isNew
                                  ? AppColors.pillActiveFg
                                  : (isAck ? AppColors.pillInactiveFg : AppColors.emerald),
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          timeStr,
                          style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textMuted),
                        ),
                      ),
                      SizedBox(
                        width: 70,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            'Open',
                            style: AppTypography.tabularMonoSmall.copyWith(
                              color: AppColors.cobalt,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
    // The TimelineBoard treatment: below the table's minimum width the table
    // keeps that width and scrolls horizontally, instead of squeezing seven
    // columns into a phone's width.
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= AppSpacing.tableMinWidth) return table;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: AppSpacing.tableMinWidth, child: table),
        );
      },
    );
  }

  static TextStyle get _headerStyle => TextStyle(
    color: AppColors.textMuted,
    fontSize: 9.5,
    fontWeight: FontWeight.bold,
    fontFamily: AppTypography.fontFamily,
    letterSpacing: 0.6,
  );
}
