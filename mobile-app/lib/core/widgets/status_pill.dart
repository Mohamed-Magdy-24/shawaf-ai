import 'package:flutter/material.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';

enum SystemStatus { online, degraded, offline, unknown }

/// Standard status pill with dot indicator.
class StatusPill extends StatelessWidget {
  final SystemStatus status;
  final String? customLabel;

  const StatusPill({
    super.key,
    required this.status,
    this.customLabel,
  });

  @override
  Widget build(BuildContext context) {
    Color dotColor;
    Color bgColor;
    Color borderColor;
    String labelText;

    switch (status) {
      case SystemStatus.online:
        dotColor = AppColors.successGreen;
        bgColor = AppColors.successGlow;
        borderColor = AppColors.successSoft;
        labelText = customLabel ?? 'ONLINE';
        break;
      case SystemStatus.degraded:
        dotColor = AppColors.sev2Amber;
        bgColor = AppColors.sev2AmberGlow;
        borderColor = AppColors.sev2AmberSoft;
        labelText = customLabel ?? 'DEGRADED';
        break;
      case SystemStatus.unknown:
        dotColor = AppColors.muted;
        bgColor = AppColors.pillInactiveBg;
        borderColor = AppColors.border;
        labelText = customLabel ?? 'NO SIGNAL';
        break;
      case SystemStatus.offline:
        dotColor = AppColors.sev1Red;
        bgColor = AppColors.sev1RedGlow;
        borderColor = AppColors.sev1RedSoft;
        labelText = customLabel ?? 'OFFLINE';
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 3.0),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: AppSpacing.roundedFull,
        border: Border.all(color: borderColor, width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          AppSpacing.hGap6,
          Text(
            labelText,
            style: AppTypography.labelSmall.copyWith(
              color: dotColor,
              fontWeight: FontWeight.bold,
              fontSize: 10,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }
}

/// B2B SaaS Planner Pill Chip: Black pill for active states, muted gray pill for inactive.
class PillChip extends StatelessWidget {
  final String label;
  final bool isActive;
  final VoidCallback? onTap;
  final IconData? icon;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  const PillChip({
    super.key,
    required this.label,
    required this.isActive,
    this.onTap,
    this.icon,
    this.trailing,
    this.padding = const EdgeInsets.symmetric(horizontal: 10.0, vertical: 5.0),
  });

  @override
  Widget build(BuildContext context) {
    final bg = isActive ? AppColors.pillActiveBg : AppColors.pillInactiveBg;
    final fg = isActive ? AppColors.pillActiveFg : AppColors.pillInactiveFg;
    final borderColor = isActive ? AppColors.pillActiveBg : AppColors.border;

    final chipContent = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppSpacing.roundedFull,
        border: Border.all(color: borderColor, width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: fg),
            AppSpacing.hGap4,
          ],
          Text(
            label,
            style: AppTypography.labelSmall.copyWith(
              color: fg,
              fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
              fontSize: 11,
              letterSpacing: 0.2,
            ),
          ),
          if (trailing != null) ...[
            AppSpacing.hGap6,
            trailing!,
          ],
        ],
      ),
    );

    if (onTap != null) {
      return Material(
        color: AppColors.transparent,
        borderRadius: AppSpacing.roundedFull,
        child: InkWell(
          borderRadius: AppSpacing.roundedFull,
          onTap: onTap,
          child: chipContent,
        ),
      );
    }

    return chipContent;
  }
}
