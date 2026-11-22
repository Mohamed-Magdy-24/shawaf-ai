import 'package:flutter/material.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

/// Reusable atomic container card with consistent border, soft shadows, and 12-16px radius.
/// Supports `isDark: true` for inverted dark charcoal emphasis cards.
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final Color? borderColor;
  final double borderWidth;
  final BorderRadius borderRadius;
  final List<BoxShadow>? boxShadow;
  final bool isDark;
  final VoidCallback? onTap;

  const AppCard({
    super.key,
    required this.child,
    this.padding = AppSpacing.p16,
    this.backgroundColor,
    this.borderColor,
    this.borderWidth = 1.0,
    this.borderRadius = AppSpacing.roundedLg,
    this.boxShadow,
    this.isDark = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveBg = isDark
        ? AppColors.surfaceDark
        : (backgroundColor ?? AppColors.surface);

    final effectiveBorder = isDark
        ? const Color(0xFF2C2D30)
        : (borderColor ?? AppColors.border);

    final effectiveShadow = isDark
        ? null
        : (boxShadow ??
            const [
              BoxShadow(
                color: Color(0x06000000),
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ]);

    final cardContent = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: effectiveBg,
        borderRadius: borderRadius,
        border: Border.all(color: effectiveBorder, width: borderWidth),
        boxShadow: effectiveShadow,
      ),
      child: child,
    );

    if (onTap != null) {
      return Material(
        color: AppColors.transparent,
        borderRadius: borderRadius,
        child: InkWell(
          borderRadius: borderRadius,
          onTap: onTap,
          child: cardContent,
        ),
      );
    }

    return cardContent;
  }
}
