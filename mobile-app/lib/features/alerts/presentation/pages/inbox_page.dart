import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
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
import '../cubit/alert_inbox_cubit.dart';

/// Violations & Incidents Inbox: Light B2B SaaS Planner design language.
/// - Filter bar with black pills for active filter, muted gray pills for inactive.
/// - Table with light styled rows, subtle 1px dividers, and status pills
///   (black pill for active/new, muted gray for resolved/acknowledged).
class InboxPage extends StatefulWidget {
  const InboxPage({super.key});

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
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle_outline, color: AppColors.emerald, size: 20),
                AppSpacing.hGap12,
                Expanded(
                  child: Text(
                    'Export downloaded (${(bytes.length / 1024).toStringAsFixed(1)} KB): $savedPath',
                    style: AppTypography.tabularMonoSmall.copyWith(color: Colors.white),
                  ),
                ),
              ],
            ),
            backgroundColor: AppColors.primary,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isExporting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Export failed. Check your connection and permissions, then retry.'),
            backgroundColor: AppColors.crimson,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        if (siteState is SiteInitial) {
          context.read<SiteCubit>().loadSites();
          return const Center(child: CircularProgressIndicator(color: AppColors.primary));
        }

        if (siteState is SiteError) {
          final isAuthError = siteState.message.toLowerCase().contains('unauthorized') ||
              siteState.message.toLowerCase().contains('401') ||
              siteState.message.toLowerCase().contains('session expired');
          return ErrorStateView(
            errorMessage: siteState.message,
            actionLabel: isAuthError ? 'SIGN IN' : 'RETRY',
            onRetry: () {
              if (isAuthError) {
                context.go('/login');
              } else {
                context.read<SiteCubit>().loadSites();
              }
            },
          );
        }

        if (siteState is! SiteLoaded) {
          return const Center(child: CircularProgressIndicator(color: AppColors.primary));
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

              final filteredAlerts = _selectedSeverity == 'ALL'
                  ? allAlerts
                  : allAlerts.where((a) => a.severity.toUpperCase() == _selectedSeverity).toList();

              return SingleChildScrollView(
                padding: AppSpacing.p20,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (degradedError != null) ...[
                      DegradedBanner(
                        message: degradedError,
                        onRetry: () => context.read<AlertInboxCubit>().loadAlerts(currentSite.id),
                      ),
                      AppSpacing.vGap16,
                    ],
                    _buildHeader(context, currentSite),
                    AppSpacing.vGap16,
                    _buildFilterBar(),
                    AppSpacing.vGap16,
                    filteredAlerts.isEmpty
                        ? EmptyStateView(
                            icon: Icons.verified_user_outlined,
                            title: 'No Active Safety Alerts',
                            description: 'All zones in ${currentSite.code} are operating within normal safety compliance thresholds.',
                            actionLabel: 'REFRESH INCIDENTS',
                            onAction: () => context.read<AlertInboxCubit>().loadAlerts(currentSite.id),
                          )
                        : _buildTable(context, filteredAlerts),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, Site site) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text('Alert & Violation Records', style: AppTypography.titleLarge),
                  AppSpacing.hGap8,
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: const BoxDecoration(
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
              const Text(
                'Transactional outbox events with mandatory FR-ALT-008 audit transitions & Power BI export.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        AppSpacing.hGap16,
        Row(
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.download, size: 14, color: AppColors.textPrimary),
              label: const Text('EXPORT CSV', style: AppTypography.tabularMonoSmall),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.textPrimary,
                backgroundColor: AppColors.surface,
                side: const BorderSide(color: AppColors.border),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
              ),
              onPressed: _isExporting ? null : () => _exportFile(site, 'csv'),
            ),
            AppSpacing.hGap8,
            ElevatedButton.icon(
              icon: const Icon(Icons.table_view, size: 14, color: Colors.white),
              label: const Text('EXPORT EXCEL', style: AppTypography.tabularMonoSmall),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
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
        ),
      ],
    );
  }

  Widget _buildFilterBar() {
    const severities = ['ALL', 'SEV1', 'SEV2', 'SEV3'];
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
                  sev,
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
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Table Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            decoration: const BoxDecoration(
              color: AppColors.elevated,
              borderRadius: BorderRadius.vertical(top: Radius.circular(13)),
              border: Border(bottom: BorderSide(color: AppColors.borderline)),
            ),
            child: const Row(
              children: [
                Expanded(flex: 2, child: Text('SEVERITY', style: _headerStyle)),
                Expanded(flex: 3, child: Text('EVENT / ZONE', style: _headerStyle)),
                Expanded(flex: 2, child: Text('PERSON ID', style: _headerStyle)),
                Expanded(flex: 2, child: Text('CAMERA', style: _headerStyle)),
                Expanded(flex: 2, child: Text('STATUS', style: _headerStyle)),
                Expanded(flex: 2, child: Text('TIME (UTC)', style: _headerStyle)),
                SizedBox(width: 70, child: Text('ACTION', style: _headerStyle, textAlign: TextAlign.right)),
              ],
            ),
          ),
          // Rows
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: alerts.length,
            separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.borderline),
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
                          a.eventType.replaceAll('_', ' '),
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
                                    const Icon(Icons.person_outline, size: 12, color: AppColors.cobalt),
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
                                  : (isAck ? AppColors.pillInactiveBg : const Color(0xFFDCFCE7)),
                              borderRadius: AppSpacing.roundedFull,
                              border: Border.all(
                                color: isNew ? AppColors.pillActiveBg : AppColors.border,
                                width: 0.8,
                              ),
                            ),
                            child: Text(
                              a.state.toUpperCase(),
                              style: AppTypography.tabularMonoSmall.copyWith(
                                fontSize: 9.5,
                                color: isNew
                                  ? AppColors.pillActiveFg
                                  : (isAck ? AppColors.pillInactiveFg : const Color(0xFF16A34A)),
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
                            'AUDIT >',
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
  }

  static const TextStyle _headerStyle = TextStyle(
    color: AppColors.textMuted,
    fontSize: 9.5,
    fontWeight: FontWeight.bold,
    fontFamily: 'JetBrains Mono',
    letterSpacing: 0.6,
  );
}
