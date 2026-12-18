import 'package:material_ui/material_ui.dart';
import 'app_colors.dart';

/// Compact modern sans-serif typography scale (Inter) for Shawaf AI B2B SaaS Planner.
class AppTypography {
  const AppTypography._();

  static const String fontFamily = 'Outfit';

  /// Page-title size used with [displayLarge] on top-level screens.
  static const double pageTitleSize = 34;

  // Page Headings
  static TextStyle get displayLarge => TextStyle(
    fontFamily: fontFamily,
    fontSize: 26,
    fontWeight: FontWeight.bold,
    letterSpacing: -0.5,
    color: AppColors.textPrimary,
  );

  static TextStyle get headlineMedium => TextStyle(
    fontFamily: fontFamily,
    fontSize: 20,
    fontWeight: FontWeight.bold,
    letterSpacing: -0.2,
    color: AppColors.textPrimary,
  );

  // Section & Card Titles
  static TextStyle get titleLarge => TextStyle(
    fontFamily: fontFamily,
    fontSize: 18,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.1,
    color: AppColors.textPrimary,
  );

  static TextStyle get titleMedium => TextStyle(
    fontFamily: fontFamily,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    letterSpacing: 0,
    color: AppColors.textPrimary,
  );

  static TextStyle get titleSmall => TextStyle(
    fontFamily: fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0,
    color: AppColors.textPrimary,
  );

  // Body Styles
  static TextStyle get bodyLarge => TextStyle(
    fontFamily: fontFamily,
    fontSize: 14,
    fontWeight: FontWeight.normal,
    letterSpacing: 0.1,
    color: AppColors.textPrimary,
  );

  static TextStyle get bodyMedium => TextStyle(
    fontFamily: fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.normal,
    letterSpacing: 0.1,
    color: AppColors.textSecondary,
  );

  static TextStyle get bodySmall => TextStyle(
    fontFamily: fontFamily,
    fontSize: 12,
    fontWeight: FontWeight.normal,
    letterSpacing: 0.1,
    color: AppColors.textMuted,
  );

  // Labels & Chips
  static TextStyle get labelLarge => TextStyle(
    fontFamily: fontFamily,
    fontSize: 13,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
    color: AppColors.primaryTextOn,
  );

  static TextStyle get labelSmall => TextStyle(
    fontFamily: fontFamily,
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
    color: AppColors.textSecondary,
  );

  // Tiny Muted Metadata
  static TextStyle get metadata => TextStyle(
    fontFamily: fontFamily,
    fontSize: 10,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.2,
    color: AppColors.dim,
  );

  // Monospace & Tabular Figures
  static TextStyle get monospace => TextStyle(
    fontSize: 12,
    fontFamily: fontFamily,
    fontFeatures: const [FontFeature.tabularFigures()],
    fontWeight: FontWeight.w500,
    letterSpacing: 0.1,
    color: AppColors.textPrimary,
  );

  static TextStyle get tabularMono => TextStyle(
    fontSize: 13,
    fontFamily: fontFamily,
    fontFeatures: const [FontFeature.tabularFigures()],
    fontWeight: FontWeight.w600,
    letterSpacing: 0.1,
    color: AppColors.textPrimary,
  );

  static TextStyle get tabularMonoSmall => TextStyle(
    fontSize: 11,
    fontFamily: fontFamily,
    fontFeatures: const [FontFeature.tabularFigures()],
    fontWeight: FontWeight.w500,
    letterSpacing: 0.2,
    color: AppColors.textSecondary,
  );

  /// Small ID tag drawn above a person on live video. Always uses the bundled font: a style without
  /// a bundled family renders blank text on the web build (no font download there).
  static const TextStyle overlayTag = TextStyle(
    fontFamily: fontFamily,
    fontSize: 9.5,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
    height: 1.1,
    color: Color(0xFFFFFFFF),
  );
}
