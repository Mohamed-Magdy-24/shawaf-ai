import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';

/// Security Audit Trail & Governance Log Page: Light B2B SaaS Planner design language.
/// - One dark charcoal filled card: "Immutable ledger integrity & verification".
/// - Table with 14px rounded corners, 1px dividers, and pill status badges.
class AuditTrailPage extends StatelessWidget {
  const AuditTrailPage({super.key});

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
            _buildDarkEmphasisCard(context),
            AppSpacing.vGap20,
            _buildAuditTable(context),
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
              Row(
                children: [
                  const Text('Security Audit Trail & Governance Log', style: AppTypography.titleLarge),
                  AppSpacing.hGap8,
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: const BoxDecoration(
                      color: AppColors.pillActiveBg,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      'IMMUTABLE LEDGER',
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
                'Immutable ledger of operator actions, incident lifecycle transitions, and credential modifications.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        Row(
          children: [
            AppButton(
              label: 'SETTINGS & RBAC',
              variant: ButtonVariant.outlined,
              icon: Icons.settings_outlined,
              onPressed: () => context.go('/settings'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDarkEmphasisCard(BuildContext context) {
    return AppCard(
      isDark: true,
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: const BoxDecoration(
                      color: Color(0xFF2563EB),
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      'INTEGRITY VERIFICATION',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                  AppSpacing.hGap8,
                  Text(
                    'SHA-256 Hash Chaining Active',
                    style: AppTypography.tabularMonoSmall.copyWith(
                      color: AppColors.textOnDarkMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF27272A),
                  borderRadius: AppSpacing.roundedXs,
                  border: Border.all(color: const Color(0xFF3F3F46)),
                ),
                child: Text(
                  '100% UNTAMPERED',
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
            'Cryptographic Governance & Audit Invariant',
            style: AppTypography.titleLarge.copyWith(
              color: AppColors.textOnDark,
              fontWeight: FontWeight.bold,
            ),
          ),
          AppSpacing.vGap6,
          Text(
            'Transactional outbox events record all state transitions (FR-ALT-008), camera registrations, and operator logins with actor signatures and UTC microsecond precision.',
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
                icon: const Icon(Icons.download, size: 16, color: Color(0xFF1C1D1F)),
                label: const Text('EXPORT AUDIT REPORT (CSV)'),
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
                      content: Text('Downloading audit ledger: audit_trail_export.csv'),
                      backgroundColor: AppColors.primary,
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAuditTable(BuildContext context) {
    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: const BoxDecoration(
              color: AppColors.canvas,
              borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
              border: Border(bottom: BorderSide(color: AppColors.borderline)),
            ),
            child: const Row(
              children: [
                Expanded(flex: 2, child: Text('TIMESTAMP', style: _headerStyle)),
                Expanded(flex: 2, child: Text('ACTOR', style: _headerStyle)),
                Expanded(flex: 3, child: Text('ACTION / EVENT', style: _headerStyle)),
                Expanded(flex: 2, child: Text('STATUS', style: _headerStyle)),
              ],
            ),
          ),
          _buildAuditRow('16:07:09 UTC', 'admin_corp', 'CAMERA_ONBOARD: BNF Loading Dock Camera 01', 'COMMITTED', AppColors.emerald, true),
          const Divider(height: 1, color: AppColors.borderline),
          _buildAuditRow('16:05:22 UTC', 'admin_corp', 'OPERATOR_LOGIN: JWT Session Initialized', 'AUTHENTICATED', AppColors.emerald, true),
          const Divider(height: 1, color: AppColors.borderline),
          _buildAuditRow('15:48:36 UTC', 'system', 'SITE_NAMING_VERIFICATION: BNF & RNF Canonical Enforced', 'AUDITED', AppColors.cobalt, false),
          const Divider(height: 1, color: AppColors.borderline),
          _buildAuditRow('11:32:19 UTC', 'admin_corp', 'EMPLOYEE_ENROLLMENT: Mohamed Magdy (EMP-6135)', 'ENROLLED', AppColors.emerald, false),
        ],
      ),
    );
  }

  Widget _buildAuditRow(String time, String actor, String event, String status, Color statusColor, bool isPrimary) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(flex: 2, child: Text(time, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted))),
          Expanded(flex: 2, child: Text(actor, style: AppTypography.tabularMonoSmall.copyWith(fontWeight: FontWeight.bold))),
          Expanded(flex: 3, child: Text(event, style: AppTypography.bodySmall)),
          Expanded(
            flex: 2,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: isPrimary ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                  borderRadius: AppSpacing.roundedFull,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
                    ),
                    AppSpacing.hGap6,
                    Text(
                      status,
                      style: TextStyle(
                        color: isPrimary ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                        fontSize: 9.5,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'JetBrains Mono',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static const TextStyle _headerStyle = TextStyle(
    color: AppColors.muted,
    fontSize: 10,
    fontWeight: FontWeight.w600,
    fontFamily: 'JetBrains Mono',
    letterSpacing: 0.8,
  );
}
