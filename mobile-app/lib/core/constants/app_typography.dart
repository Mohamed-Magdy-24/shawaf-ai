import 'package:material_ui/material_ui.dart';
import '../theme/app_colors.dart';

/// Industrial Typography Specification
/// Conforms to Section 2.2 of PROPOSED_PRODUCT_UX_BLUEPRINT.md
class AppTypography {
  const AppTypography._();

  static const String fontFamilySans = 'Outfit';
  static const String fontFamilyMono = 'Outfit';

  static TextStyle get display => TextStyle(
    fontSize: 28.0,
    fontWeight: FontWeight.w700,
    height: 32.0 / 28.0,
    letterSpacing: -0.02,
    color: AppColors.textPrimary,
  );

  static TextStyle get heading1 => TextStyle(
    fontSize: 20.0,
    fontWeight: FontWeight.w600,
    height: 26.0 / 20.0,
    letterSpacing: -0.01,
    color: AppColors.textPrimary,
  );

  static TextStyle get heading2 => TextStyle(
    fontSize: 16.0,
    fontWeight: FontWeight.w600,
    height: 22.0 / 16.0,
    color: AppColors.textPrimary,
  );

  static TextStyle get body => TextStyle(
    fontSize: 14.0,
    fontWeight: FontWeight.w400,
    height: 20.0 / 14.0,
    color: AppColors.textPrimary,
  );

  static TextStyle get bodySecondary => TextStyle(
    fontSize: 14.0,
    fontWeight: FontWeight.w400,
    height: 20.0 / 14.0,
    color: AppColors.textSecondary,
  );

  static TextStyle get caption => TextStyle(
    fontSize: 12.0,
    fontWeight: FontWeight.w500,
    height: 16.0 / 12.0,
    color: AppColors.textSecondary,
  );

  static TextStyle get badge => TextStyle(
    fontSize: 11.0,
    fontWeight: FontWeight.w700,
    height: 14.0 / 11.0,
    letterSpacing: 0.5,
    color: AppColors.textPrimary,
  );

  // Monospace Telemetry Styles
  static TextStyle get telemetry => TextStyle(
    fontFamily: fontFamilyMono,
    fontFamilyFallback: const ['Courier New', 'monospace'],
    fontSize: 13.0,
    fontWeight: FontWeight.w500,
    height: 18.0 / 13.0,
    color: AppColors.textPrimary,
  );

  static TextStyle get telemetrySmall => TextStyle(
    fontFamily: fontFamilyMono,
    fontFamilyFallback: const ['Courier New', 'monospace'],
    fontSize: 11.0,
    fontWeight: FontWeight.w500,
    height: 14.0 / 11.0,
    color: AppColors.textSecondary,
  );
}
