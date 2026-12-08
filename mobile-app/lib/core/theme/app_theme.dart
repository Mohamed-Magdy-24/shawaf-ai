import 'package:material_ui/material_ui.dart';
import 'app_colors.dart';
import 'app_typography.dart';
import 'app_spacing.dart';
import 'app_effects.dart';
import 'app_icons.dart';

export 'app_colors.dart';
export 'app_typography.dart';
export 'app_spacing.dart';
export 'app_effects.dart';
export 'app_icons.dart';

/// Central ThemeData composer for Shawaf AI (B2B SaaS Planner Design Language).
class AppTheme {
  const AppTheme._();

  // Backward compatibility getters
  static Color get background => AppColors.background;
  static Color get surface => AppColors.surface;
  static Color get surfaceLight => AppColors.surfaceLight;
  static Color get border => AppColors.border;
  static Color get primaryTeal => AppColors.primary;
  static Color get primaryTealDark => AppColors.primaryDark;
  static Color get textPrimary => AppColors.textPrimary;
  static Color get textSecondary => AppColors.textSecondary;
  static Color get textMuted => AppColors.textMuted;
  static Color get sev1Red => AppColors.sev1Red;
  static Color get sev2Amber => AppColors.sev2Amber;
  static Color get sev3Blue => AppColors.sev3Blue;
  static Color get successGreen => AppColors.successGreen;

  static ThemeData get current {
    final isDark = AppColors.dark;
    return ThemeData(
      useMaterial3: true,
      brightness: isDark ? Brightness.dark : Brightness.light,
      fontFamily: AppTypography.fontFamily,
      // Rows and tiles: a flat grey wash on hover, no Material ripple (reference behaviour).
      hoverColor: AppColors.pillInactiveBg.withValues(alpha: 0.6),
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      scaffoldBackgroundColor: AppColors.canvas,
      primaryColor: AppColors.primary,
      cardColor: AppColors.surface,
      dividerColor: AppColors.border,
      colorScheme: ColorScheme(
        brightness: isDark ? Brightness.dark : Brightness.light,
        primary: AppColors.primary,
        secondary: AppColors.cobalt,
        onSecondary: AppColors.primaryTextOn,
        surface: AppColors.surface,
        error: AppColors.sev1Red,
        onPrimary: AppColors.primaryTextOn,
        onSurface: AppColors.textPrimary,
        onError: AppColors.primaryTextOn,
      ),
      // Scrollbars hide on their own: they show while scrolling, hovering the edge or dragging, then fade out.
      // Black/white/grey like the rest. Phones keep their own.
      scrollbarTheme: ScrollbarThemeData(
        thumbVisibility: const WidgetStatePropertyAll(false),
        trackVisibility: const WidgetStatePropertyAll(false),
        thickness: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.hovered) || s.contains(WidgetState.dragged) ? 12.0 : 9.0),
        radius: const Radius.circular(8),
        interactive: true,
        thumbColor: WidgetStateProperty.resolveWith((s) => AppColors.textMuted.withValues(alpha: s.contains(WidgetState.hovered) || s.contains(WidgetState.dragged) ? 0.95 : 0.7)),
        trackColor: WidgetStatePropertyAll(AppColors.pillInactiveBg.withValues(alpha: 0.6)),
        trackBorderColor: WidgetStatePropertyAll(AppColors.borderline),
        crossAxisMargin: 3,
        minThumbLength: 48,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.canvas,
        surfaceTintColor: Colors.transparent,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        toolbarHeight: 72,
        titleSpacing: 24,
        titleTextStyle: AppTypography.displayLarge.copyWith(fontSize: 30),
        iconTheme: IconThemeData(color: AppColors.textPrimary),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: AppColors.surface,
        selectedItemColor: AppColors.primary,
        unselectedItemColor: AppColors.textMuted,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),
      textTheme: TextTheme(
        displayLarge: AppTypography.displayLarge,
        headlineMedium: AppTypography.headlineMedium,
        titleLarge: AppTypography.titleLarge,
        titleMedium: AppTypography.titleMedium,
        titleSmall: AppTypography.titleSmall,
        bodyLarge: AppTypography.bodyLarge,
        bodyMedium: AppTypography.bodyMedium,
        bodySmall: AppTypography.bodySmall,
        labelLarge: AppTypography.labelLarge,
        labelSmall: AppTypography.labelSmall,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: AppColors.ink,
        contentTextStyle: TextStyle(color: AppColors.onInk, fontFamily: AppTypography.fontFamily, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
      ),
      focusColor: AppColors.ink.withValues(alpha: 0.10),
      filledButtonTheme: FilledButtonThemeData(style: _focusRing(FilledButton.styleFrom(), onFill: true)),
      textButtonTheme: TextButtonThemeData(style: _focusRing(TextButton.styleFrom())),
      iconButtonTheme: IconButtonThemeData(style: _focusRing(IconButton.styleFrom())),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.primary,
          foregroundColor: AppColors.primaryTextOn,
          disabledBackgroundColor: AppColors.primary.withValues(alpha: AppColors.disabledFillAlpha),
          disabledForegroundColor: AppColors.primaryTextOn,
          elevation: 0,
          textStyle: AppTypography.labelLarge,
          shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedMd),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          minimumSize: const Size(AppSpacing.minTouchTarget, AppSpacing.minTouchTarget),
        ).copyWith(side: _ringSide(null, onFill: true)),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.textPrimary,
          backgroundColor: AppColors.surface,
          disabledForegroundColor: AppColors.textSecondary,
          disabledBackgroundColor: AppColors.surface,
          side: BorderSide(color: AppColors.border),
          elevation: 0,
          textStyle: AppTypography.titleSmall,
          shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedMd),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          minimumSize: const Size(AppSpacing.minTouchTarget, AppSpacing.minTouchTarget),
        ).copyWith(side: _ringSide(BorderSide(color: AppColors.border))),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        hintStyle: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
        labelStyle: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
        border: OutlineInputBorder(
          borderRadius: AppSpacing.roundedMd,
          borderSide: BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: AppSpacing.roundedMd,
          borderSide: BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: AppSpacing.roundedMd,
          borderSide: BorderSide(color: AppColors.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: AppSpacing.roundedMd,
          borderSide: BorderSide(color: AppColors.sev1Red),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: AppSpacing.roundedLg,
          side: BorderSide(color: AppColors.border),
        ),
      ),
    );
  }

  /// Two-pixel ink outline that shows only while a control has keyboard focus, so Tab order is visible
  /// without changing how mouse users see the control.
  static WidgetStateProperty<BorderSide?> _ringSide(BorderSide? rest, {bool onFill = false}) => WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.focused)) return BorderSide(color: onFill ? AppColors.onInk : AppColors.ink, width: 2);
        return rest;
      });

  static ButtonStyle _focusRing(ButtonStyle base, {bool onFill = false}) => base.copyWith(side: _ringSide(null, onFill: onFill));

  static ThemeData get lightTheme => current;
  static ThemeData get darkTheme => current;
}
