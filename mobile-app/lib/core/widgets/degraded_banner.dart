import 'package:material_ui/material_ui.dart';
import '../theme/app_icons.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';

class DegradedBanner extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  final bool isOffline;

  const DegradedBanner({
    super.key,
    required this.message,
    this.onRetry,
    this.isOffline = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = isOffline ? AppColors.sev1Red : AppColors.sev2Amber;
    final fg = AppColors.primaryTextOn;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
      color: bg,
      child: Row(
        children: [
          Icon(
            isOffline ? AppIcons.offlineFilled : AppIcons.warning,
            size: 18,
            color: fg,
          ),
          AppSpacing.hGap8,
          Expanded(
            child: Text(
              message,
              style: AppTypography.labelSmall.copyWith(
                color: fg,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                foregroundColor: fg,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                minimumSize: const Size(40, 32),
              ),
              child: Text(
                'Try again',
                style: AppTypography.labelSmall.copyWith(
                  color: fg,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
