import 'package:material_ui/material_ui.dart';
import '../theme/app_icons.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';

/// Standardized severity badge for Shawaf AI (B2B SaaS Planner Design Language).
class SeverityBadge extends StatelessWidget {
  final String severity;
  final bool isFireAlarm;

  const SeverityBadge({
    super.key,
    required this.severity,
    this.isFireAlarm = false,
  });

  @override
  Widget build(BuildContext context) {
    Color bg;
    Color fg;
    Color border;
    IconData icon;

    switch (severity.toUpperCase()) {
      case 'SEV1':
      case 'CRITICAL':
        bg = AppColors.sev1RedGlow;
        fg = AppColors.sev1Red;
        border = AppColors.sev1RedSoft;
        icon = isFireAlarm ? AppIcons.critical : AppIcons.warningFilled;
        break;
      case 'SEV2':
      case 'HIGH':
        bg = AppColors.sev2AmberGlow;
        fg = AppColors.sev2Amber;
        border = AppColors.sev2AmberSoft;
        icon = AppIcons.errorRounded;
        break;
      case 'SEV3':
      case 'MEDIUM':
      default:
        bg = AppColors.sev3BlueGlow;
        fg = AppColors.sev3Blue;
        border = AppColors.sev3BlueSoft;
        icon = AppIcons.infoRounded;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.0, vertical: 3.0),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppSpacing.roundedSm,
        border: Border.all(color: border, width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: fg),
          AppSpacing.hGap4,
          Text(
            severity.isEmpty
                ? severity
                : severity[0].toUpperCase() +
                    severity.substring(1).toLowerCase(),
            style: AppTypography.labelSmall.copyWith(
              color: fg,
              fontWeight: FontWeight.bold,
              fontSize: 10.5,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}
