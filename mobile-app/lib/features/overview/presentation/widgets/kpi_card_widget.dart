import 'package:material_ui/material_ui.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';

/// Compact KPI Card for Shawaf AI (B2B SaaS Planner Design Language).
/// Supports `isDark: true` for the first inverted dark charcoal card with sparkline,
/// and clean pale white cards with soft shadows for the remaining cards.
class KpiCardWidget extends StatelessWidget {
  final String title;
  final String value;
  final String subtitle;
  final Color? valueColor;
  final Color? subtitleColor;
  final bool isDark;
  final Widget? sparkline;
  final String? trend;
  final Color? trendColor;
  final VoidCallback? onTap;

  const KpiCardWidget({
    super.key,
    required this.title,
    required this.value,
    required this.subtitle,
    this.valueColor,
    this.subtitleColor,
    this.isDark = false,
    this.sparkline,
    this.trend,
    this.trendColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (isDark) {
      return AppCard(
        isDark: true,
        padding: AppSpacing.p16,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    title.toUpperCase(),
                    style: AppTypography.tabularMonoSmall.copyWith(
                      color: AppColors.textOnDarkMuted,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                AppSpacing.hGap8,
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.darkSurfaceRaised,
                    borderRadius: AppSpacing.roundedXs,
                    border: Border.all(color: AppColors.darkBorder),
                  ),
                  child: Text(
                    subtitle,
                    style: AppTypography.tabularMonoSmall.copyWith(
                      color: subtitleColor ?? AppColors.mintOnDark,
                      fontSize: 9.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            AppSpacing.vGap12,
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Text(
                    value,
                    style: AppTypography.displayLarge.copyWith(
                      fontFamily: AppTypography.fontFamily,
                      color: valueColor ?? AppColors.textOnDark,
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (sparkline != null) sparkline!,
              ],
            ),
          ],
        ),
      );
    }

    return AppCard(
      padding: AppSpacing.p16,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  title.toUpperCase(),
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: AppColors.textMuted,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              AppSpacing.hGap8,
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (subtitleColor ?? AppColors.textMuted).withValues(alpha: 0.12),
                  borderRadius: AppSpacing.roundedXs,
                  border: Border.all(
                    color: (subtitleColor ?? AppColors.border).withValues(alpha: 0.3),
                  ),
                ),
                child: Text(
                  subtitle,
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: subtitleColor ?? AppColors.textSecondary,
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          AppSpacing.vGap12,
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Text(
                  value,
                  style: AppTypography.displayLarge.copyWith(
                    fontFamily: AppTypography.fontFamily,
                    color: valueColor ?? AppColors.textPrimary,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (sparkline != null) sparkline!,
            ],
          ),
        ],
      ),
    );
  }
}
