import 'package:material_ui/material_ui.dart';
import '../ui/press_scale.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';

enum ButtonVariant { primary, secondary, destructive, outlined }

/// Consistent atomic button for Shawaf AI (B2B SaaS Planner Design Language).
class AppButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool isLoading;
  final IconData? icon;
  final ButtonVariant variant;
  final double? width;

  const AppButton({
    super.key,
    required this.label,
    this.onPressed,
    this.isLoading = false,
    this.icon,
    this.variant = ButtonVariant.primary,
    this.width,
  });

  @override
  Widget build(BuildContext context) {
    Color bg;
    Color fg;
    BorderSide side = BorderSide.none;

    switch (variant) {
      case ButtonVariant.primary:
        bg = AppColors.primary;
        fg = AppColors.primaryTextOn;
        break;
      case ButtonVariant.secondary:
        bg = AppColors.surfaceLight;
        fg = AppColors.textPrimary;
        side = BorderSide(color: AppColors.border);
        break;
      case ButtonVariant.destructive:
        bg = AppColors.sev1Red;
        fg = AppColors.primaryTextOn;
        break;
      case ButtonVariant.outlined:
        bg = AppColors.surface;
        fg = AppColors.textPrimary;
        side = BorderSide(color: AppColors.border);
        break;
    }

    final disabled = onPressed == null || isLoading;

    return SizedBox(
      width: width,
      height: 38.0,
      child: PressScale(
          child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: bg,
          foregroundColor: fg,
          disabledBackgroundColor: bg.withValues(alpha: AppColors.disabledFillAlpha),
          disabledForegroundColor: fg,
          side: side,
          elevation: 0,
          shape:
              const RoundedRectangleBorder(borderRadius: AppSpacing.roundedMd),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        ),
        onPressed: disabled ? null : onPressed,
        child: isLoading
            ? SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(fg),
                ),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 16, color: fg),
                    AppSpacing.hGap6,
                  ],
                  Text(
                    label,
                    style: AppTypography.labelLarge.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
      )),
    );
  }
}
