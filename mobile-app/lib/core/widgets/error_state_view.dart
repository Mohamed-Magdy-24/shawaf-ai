import 'package:material_ui/material_ui.dart';
import '../theme/app_icons.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';
import 'app_button.dart';

class ErrorStateView extends StatelessWidget {
  final String errorMessage;
  final VoidCallback onRetry;
  final String actionLabel;
  final IconData icon;

  const ErrorStateView({
    super.key,
    required this.errorMessage,
    required this.onRetry,
    this.actionLabel = 'Try again',
    this.icon = AppIcons.errorRounded,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: AppSpacing.p24,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: AppSpacing.p16,
              decoration: BoxDecoration(
                color: AppColors.sev1RedGlow,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.sev1RedSoft, width: 1.0),
              ),
              child: Icon(icon, size: 40, color: AppColors.sev1Red),
            ),
            AppSpacing.vGap16,
            Text(
              'Connection or System Notice',
              textAlign: TextAlign.center,
              style: AppTypography.titleMedium.copyWith(color: AppColors.textPrimary, fontWeight: FontWeight.bold),
            ),
            AppSpacing.vGap6,
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Text(
                errorMessage,
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
              ),
            ),
            AppSpacing.vGap20,
            AppButton(
              label: actionLabel,
              icon: AppIcons.refresh,
              onPressed: onRetry,
              variant: ButtonVariant.primary,
            ),
          ],
        ),
      ),
    );
  }
}
