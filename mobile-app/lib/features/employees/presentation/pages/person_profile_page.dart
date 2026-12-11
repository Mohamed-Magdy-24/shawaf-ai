import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/errors/error_message.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../core/widgets/severity_badge.dart';
import '../../../../core/network/api_client.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
part 'person_profile_sections.dart';

/// Person Profile Page: Light B2B SaaS Planner dossier.
/// - Clean light dossier with dark inverted KPI card for repeat offender status.
/// - Pale white cards for metrics and coverage locations.
/// - Incident history list with black pills for active events.
class PersonProfilePage extends StatefulWidget {
  final String personId;
  final String fullName;
  final String department;
  final int totalViolations;
  final int violationsPast7Days;
  final String mostCommonViolation;
  final List<String> sitesSeen;
  final List<String> camerasSeen;
  final List<Map<String, dynamic>> incidents;
  final String? siteId;

  const PersonProfilePage({
    super.key,
    this.personId = 'UNIDENTIFIED',
    this.fullName = 'Unidentified Personnel',
    this.department = 'Unknown',
    this.totalViolations = 0,
    this.violationsPast7Days = 0,
    this.mostCommonViolation = 'NONE',
    this.sitesSeen = const [],
    this.camerasSeen = const [],
    this.incidents = const [],
    this.siteId,
  });

  @override
  State<PersonProfilePage> createState() => _PersonProfilePageState();
}

class _PersonProfilePageState extends State<PersonProfilePage> {
  late String _fullName;
  late String _department;
  late int _totalViolations;
  late int _violationsPast7Days;
  late String _mostCommonViolation;
  late List<String> _sitesSeen;
  late List<String> _camerasSeen;
  late List<Map<String, dynamic>> _incidents;
  bool _isLoading = false;
  String? _errorMessage;

  bool get isUnidentified =>
      widget.personId.toUpperCase() == 'UNIDENTIFIED' ||
      widget.personId.isEmpty;
  bool get isRepeatOffender => _violationsPast7Days > 3;

  @override
  void initState() {
    super.initState();
    _fullName = widget.fullName;
    _department = widget.department;
    _totalViolations = widget.totalViolations;
    _violationsPast7Days = widget.violationsPast7Days;
    _mostCommonViolation = widget.mostCommonViolation;
    _sitesSeen = List.from(widget.sitesSeen);
    _camerasSeen = List.from(widget.camerasSeen);
    _incidents = List.from(widget.incidents);

    if (_incidents.isEmpty && !isUnidentified) {
      _loadProfile();
    }
  }

  Future<void> _loadProfile() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final siteState =
          sl.isRegistered<SiteCubit>() ? sl<SiteCubit>().state : null;
      final siteId = widget.siteId ??
          (siteState is SiteLoaded ? siteState.selectedSite.id : null) ??
          '';
      if (siteId.isEmpty) {
        throw StateError('Select a site before loading a profile');
      }

      // The legacy people-analytics profile (a detected-person identity,
      // not a registry record): the one page read that never grew a feature
      // repository. It goes through the core client directly, the same
      // one-off pattern the camera admin actions use, until the identity
      // surfaces absorb it.
      final raw = await sl<IApiClient>().get(
          '/api/v1/persons/${widget.personId}',
          queryParams: {'site_id': siteId});
      final res = raw is Map<String, dynamic> ? raw : <String, dynamic>{};
      if (mounted) {
        setState(() {
          _fullName = res['full_name'] as String? ?? _fullName;
          _department = res['department'] as String? ?? _department;
          _totalViolations =
              res['total_violations'] as int? ?? _totalViolations;
          _violationsPast7Days =
              res['violations_7_days'] as int? ?? _violationsPast7Days;
          _mostCommonViolation =
              res['most_common_violation'] as String? ?? _mostCommonViolation;
          if (res['sites_seen'] is List) {
            _sitesSeen =
                (res['sites_seen'] as List).map((e) => e.toString()).toList();
          }
          if (res['cameras_seen'] is List) {
            _camerasSeen =
                (res['cameras_seen'] as List).map((e) => e.toString()).toList();
          }
          if (res['incident_history'] is List) {
            _incidents =
                (res['incident_history'] as List).cast<Map<String, dynamic>>();
          }
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _errorMessage = errorMessage(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        title: Text('Dossier · ${widget.personId}'),
      ),
      body: _isLoading
          ? Center(child: CircularProgressIndicator(color: AppColors.primary))
          : _errorMessage != null && _incidents.isEmpty
              ? ErrorStateView(
                  errorMessage: _errorMessage!,
                  actionLabel: 'Try again',
                  onRetry: _loadProfile,
                )
              : SingleChildScrollView(
                  padding: AppSpacing.p20,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: Reveal.stagger([
                      _buildProfileHeader(context),
                      AppSpacing.vGap20,
                      _buildKpiMetricsGrid(),
                      AppSpacing.vGap20,
                      _buildDeploymentLocations(),
                      AppSpacing.vGap20,
                      _buildIncidentTimelineSection(),
                    ]),
                  ),
                ),
    );
  }

  Widget _buildProfileHeader(BuildContext context) {
    return AppCard(
      padding: AppSpacing.p20,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: isRepeatOffender
                  ? AppColors.sev1RedGlow
                  : AppColors.surfaceLight,
              shape: BoxShape.circle,
              border: Border.all(
                color:
                    isRepeatOffender ? AppColors.sev1Red : AppColors.borderline,
                width: 1.5,
              ),
            ),
            child: Icon(
              isUnidentified ? AppIcons.noAccounts : AppIcons.personFilled,
              size: 32,
              color: isRepeatOffender ? AppColors.sev1Red : AppColors.primary,
            ),
          ),
          AppSpacing.hGap16,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(isUnidentified ? 'Unidentified Personnel' : _fullName,
                        style: AppTypography.titleLarge),
                    AppSpacing.hGap8,
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.pillActiveBg,
                        borderRadius: AppSpacing.roundedFull,
                      ),
                      child: Text(
                        widget.personId,
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.pillActiveFg,
                          fontWeight: FontWeight.bold,
                          fontSize: 10,
                        ),
                      ),
                    ),
                    if (isRepeatOffender) ...[
                      AppSpacing.hGap8,
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.sev1Red,
                          borderRadius: AppSpacing.roundedFull,
                        ),
                        child: Text(
                          'REPEAT OFFENDER (>3 in 7d)',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            color: AppColors.onInk,
                            fontWeight: FontWeight.bold,
                            fontSize: 9.5,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                AppSpacing.vGap4,
                Text(
                  isUnidentified
                      ? 'Identity: Pending Biometric Recognition · Department: Unassigned Facility Personnel'
                      : 'Department: $_department · Employment Status: Active Enterprise Badge',
                  style: AppTypography.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiMetricsGrid() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth > 800;
        return GridView.count(
          crossAxisCount: isWide ? 4 : 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: isWide ? 2.4 : 1.7,
          children: [
            // Card 1: Inverted dark charcoal card (#1C1D1F) for repeat offender status
            KpiCardWidget(
              title: 'Repeat Offender Risk',
              value: '$_violationsPast7Days in 7d',
              subtitle: isRepeatOffender ? 'Threshold exceeded' : 'Compliant',
              subtitleColor: isRepeatOffender
                  ? AppColors.crimsonLight
                  : AppColors.mintOnDark,
              isDark: true,
            ),
            // Card 2: Pale white card
            KpiCardWidget(
              title: 'Total Violations',
              value: '$_totalViolations',
              subtitle: 'All time',
              subtitleColor: AppColors.textMuted,
            ),
            // Card 3: Pale white card
            KpiCardWidget(
              title: 'Primary Offense',
              value: _mostCommonViolation.replaceAll('_', ' '),
              subtitle: 'Most common',
              subtitleColor: AppColors.amber,
            ),
            // Card 4: Pale white card
            KpiCardWidget(
              title: 'Sites Logged',
              value: '${_sitesSeen.length}',
              subtitle: 'Across sites',
              subtitleColor: AppColors.cobalt,
            ),
          ],
        );
      },
    );
  }
}
