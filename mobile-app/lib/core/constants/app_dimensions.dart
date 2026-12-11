/// Layout and Spacing Constants
/// Conforms to 8pt Grid System & Minimum Touch Target Guidelines (min 48x48dp)
///
/// Responsive breakpoints live in exactly one place: AppBreakpoints
/// (core/theme/app_effects.dart). This class carries no breakpoints of its
/// own — its former 600/1024/1440 set had no callers and disagreed with
/// AppBreakpoints about what "desktop" means.
class AppDimensions {
  const AppDimensions._();

  // Spacing Scale
  static const double spacing2 = 2.0;
  static const double spacing4 = 4.0;
  static const double spacing6 = 6.0;
  static const double spacing8 = 8.0;
  static const double spacing12 = 12.0;
  static const double spacing14 = 14.0;
  static const double spacing16 = 16.0;
  static const double spacing20 = 20.0;
  static const double spacing24 = 24.0;
  static const double spacing32 = 32.0;
  static const double spacing48 = 48.0;
  static const double spacing64 = 64.0;

  // Touch Targets (WCAG 2.1 AA & Rugged Industrial Device Standard)
  static const double minTouchTarget = 48.0;
  static const double gloveTouchTargetHeight = 64.0;

  // Border Radii
  static const double radiusSmall = 6.0;
  static const double radiusMedium = 10.0;
  static const double radiusLarge = 14.0;
  static const double radiusFull = 999.0;

}
