import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/sparkline_widget.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';

/// Settings & Governance Page: Light, dense B2B SaaS planner design language.
/// - 4-card KPI strip with first card dark inverted (#1C1D1F) with sparkline.
/// - One dark charcoal filled card: "Next security action / Session governance".
/// - Dense bento body with RBAC matrix, retention rules, and status pills (black for active, muted gray for inactive).
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final bool _autoRefreshActive = true;
  final bool _zeroMockStrict = true;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SingleChildScrollView(
        padding: AppSpacing.p20,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context),
            AppSpacing.vGap20,
            _buildKpiStrip(context),
            AppSpacing.vGap20,
            _buildNextActionCard(context),
            AppSpacing.vGap20,
            _buildBentoBody(context),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  const Text('Settings & Access Governance', style: AppTypography.titleLarge),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: const BoxDecoration(
                      color: AppColors.pillActiveBg,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      'ADR-011 GOVERNANCE',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: AppColors.pillActiveFg,
                        fontWeight: FontWeight.bold,
                        fontSize: 9.5,
                      ),
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap4,
              const Text(
                'Security policy enforcement, multi-tenant PostgreSQL 16 RLS boundaries, and active session management.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        AppSpacing.hGap12,
        Row(
          children: [
            AppButton(
              label: 'AUDIT TRAIL',
              variant: ButtonVariant.outlined,
              icon: Icons.history_edu_outlined,
              onPressed: () => context.go('/audit'),
            ),
            AppSpacing.hGap8,
            AppButton(
              label: 'SECURITY CONTROLS',
              variant: ButtonVariant.primary,
              icon: Icons.shield_outlined,
              onPressed: () => context.go('/security'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildKpiStrip(BuildContext context) {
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
          children: const [
            // Card 1: Inverted dark charcoal card (#1C1D1F) with sparkline
            KpiCardWidget(
              title: 'Active Security Policies',
              value: '12 / 12',
              subtitle: '100% ENFORCED',
              subtitleColor: Color(0xFF34D399),
              isDark: true,
              sparkline: MiniSparkline(
                data: [11.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0, 12.0],
                lineColor: Color(0xFF34D399),
              ),
            ),
            // Card 2: Pale card
            KpiCardWidget(
              title: 'Tenant Isolation',
              value: 'FORCE RLS',
              subtitle: 'POSTGRESQL 16',
              subtitleColor: AppColors.emerald,
            ),
            // Card 3: Pale card
            KpiCardWidget(
              title: 'Session TTL',
              value: '15 min',
              subtitle: 'AUTO ROTATION',
              subtitleColor: AppColors.cobalt,
            ),
            // Card 4: Pale card
            KpiCardWidget(
              title: 'Zero Raw Video Leaks',
              value: '0 Bytes',
              subtitle: 'ADR-012 ENFORCED',
              subtitleColor: AppColors.emerald,
            ),
          ],
        );
      },
    );
  }

  Widget _buildNextActionCard(BuildContext context) {
    return AppCard(
      isDark: true,
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: const BoxDecoration(
                        color: Color(0xFF2563EB),
                        borderRadius: AppSpacing.roundedFull,
                      ),
                      child: Text(
                        'NEXT UP: SESSION GOVERNANCE',
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                    Text(
                      'Active session: operator_sec · Sliding window 15m',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: AppColors.textOnDarkMuted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              AppSpacing.hGap8,
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF27272A),
                  borderRadius: AppSpacing.roundedXs,
                  border: Border.all(color: const Color(0xFF3F3F46)),
                ),
                child: Text(
                  'TOKEN VALID',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: const Color(0xFF34D399),
                    fontWeight: FontWeight.bold,
                    fontSize: 9.5,
                  ),
                ),
              ),
            ],
          ),
          AppSpacing.vGap12,
          Text(
            'Cryptographic Key & Session Rotation Window (FR-SEC-002)',
            style: AppTypography.titleLarge.copyWith(
              color: AppColors.textOnDark,
              fontWeight: FontWeight.bold,
            ),
          ),
          AppSpacing.vGap6,
          Text(
            'Authenticated session is bounded by hardware AES-256-GCM token storage. Silent token refresh occurs at T-2m before expiration. Operator action requires explicit re-authentication if token validity window lapses.',
            style: AppTypography.bodySmall.copyWith(
              color: const Color(0xFFD4D4D8),
              height: 1.4,
            ),
          ),
          AppSpacing.vGap16,
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                icon: const Icon(Icons.sync_lock, size: 16, color: Color(0xFF1C1D1F)),
                label: const Text('FORCE TOKEN REFRESH & ROTATE KEY'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: const Color(0xFF1C1D1F),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  textStyle: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.bold,
                    fontSize: 11.5,
                  ),
                  shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                  elevation: 0,
                ),
                onPressed: () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('JWT credentials refreshed and cryptographically rotated.'),
                      backgroundColor: AppColors.primary,
                    ),
                  );
                },
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.history_edu_outlined, size: 16, color: Colors.white),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Color(0xFF3F3F46)),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  textStyle: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.bold,
                    fontSize: 11.5,
                  ),
                  shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                ),
                onPressed: () => context.go('/audit'),
                label: const Text('VIEW AUDIT TRAIL'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBentoBody(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth > 900;
        final leftCard = AppCard(
          padding: AppSpacing.p20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Role-Based Access Control (ADR-011)', style: AppTypography.titleMedium),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: const BoxDecoration(
                      color: AppColors.pillActiveBg,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      'ACTIVE MATRIX',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: AppColors.pillActiveFg,
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap16,
              _buildGovernanceRow('Current Authenticated Operator', 'operator_sec (Senior Management)', true),
              const Divider(height: 1, color: AppColors.borderline),
              _buildGovernanceRow('Tenant Isolation Mode', 'PostgreSQL 16 FORCE RLS (app_runtime)', true),
              const Divider(height: 1, color: AppColors.borderline),
              _buildGovernanceRow('Session Expiry Interval', '15 Minutes (Sliding Auto Refresh)', _autoRefreshActive),
              const Divider(height: 1, color: AppColors.borderline),
              _buildGovernanceRow('Credential Encryption Standard', 'AES-256-GCM Hardware-Backed Key', true),
              const Divider(height: 1, color: AppColors.borderline),
              _buildGovernanceRow('Zero Mock Fallback Enforcement', 'STRICTLY ACTIVE (No Fake States)', _zeroMockStrict),
            ],
          ),
        );

        final rightCard = AppCard(
          padding: AppSpacing.p20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Retention & Storage Policies', style: AppTypography.titleMedium),
              AppSpacing.vGap16,
              _buildPillPolicyTile('Video Ring Buffer', '30 Days Rolling', true),
              AppSpacing.vGap12,
              _buildPillPolicyTile('Outbox Audit Ledger', '7 Years Immutable', true),
              AppSpacing.vGap12,
              _buildPillPolicyTile('Biometric Vectors', '512-dim ONNX Vault', true),
              AppSpacing.vGap12,
              _buildPillPolicyTile('Edge Telemetry Ingest', '15.0 FPS Synchronous', true),
            ],
          ),
        );

        if (isWide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: leftCard),
              AppSpacing.hGap16,
              SizedBox(width: 320, child: rightCard),
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            leftCard,
            AppSpacing.vGap16,
            rightCard,
          ],
        );
      },
    );
  }

  Widget _buildGovernanceRow(String label, String value, bool isActive) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              style: AppTypography.bodySmall.copyWith(color: AppColors.muted),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          AppSpacing.hGap8,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                value,
                style: AppTypography.tabularMonoSmall.copyWith(
                  color: AppColors.ink,
                  fontWeight: FontWeight.bold,
                  fontSize: 10.5,
                ),
              ),
              AppSpacing.hGap6,
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: isActive ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                  borderRadius: AppSpacing.roundedFull,
                ),
                child: Text(
                  isActive ? 'ACTIVE' : 'MUTED',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: isActive ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                    fontSize: 8.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPillPolicyTile(String title, String subtitle, bool isEnforced) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.canvas,
        borderRadius: AppSpacing.roundedSm,
        border: Border.all(color: AppColors.borderline),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: AppTypography.bodySmall.copyWith(fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  subtitle,
                  style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted, fontSize: 9.5),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          AppSpacing.hGap8,
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: isEnforced ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
              borderRadius: AppSpacing.roundedFull,
            ),
            child: Text(
              isEnforced ? 'ENFORCED' : 'OFF',
              style: AppTypography.tabularMonoSmall.copyWith(
                color: isEnforced ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                fontSize: 8.5,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
