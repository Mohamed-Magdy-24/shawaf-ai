import 'package:material_ui/material_ui.dart';
import 'app_colors.dart';

/// Radii, shadows and motion for the soft-card design language. One place, no literals in pages.
class AppRadius {
  const AppRadius._();
  static const double card = 24;
  static const double inner = 16;
  static const double chip = 12;
  static const double pill = 999;
  static const BorderRadius cardAll = BorderRadius.all(Radius.circular(card));
  static const BorderRadius innerAll = BorderRadius.all(Radius.circular(inner));
  static const BorderRadius chipAll = BorderRadius.all(Radius.circular(chip));
  static const BorderRadius pillAll = BorderRadius.all(Radius.circular(pill));
}

class AppShadows {
  const AppShadows._();

  static List<BoxShadow> get card => [
        BoxShadow(color: AppColors.dark ? const Color(0x59000000) : const Color(0x0F1A1C14), blurRadius: 28, offset: const Offset(0, 10)),
        BoxShadow(color: AppColors.dark ? const Color(0x33000000) : const Color(0x0A1A1C14), blurRadius: 3, offset: const Offset(0, 1)),
      ];

  static List<BoxShadow> get floating => [
        BoxShadow(color: AppColors.dark ? const Color(0x73000000) : const Color(0x1A1A1C14), blurRadius: 36, offset: const Offset(0, 14)),
        BoxShadow(color: AppColors.dark ? const Color(0x40000000) : const Color(0x0F1A1C14), blurRadius: 4, offset: const Offset(0, 1)),
      ];

  static List<BoxShadow> get button => [
        const BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 6)),
      ];
}

class AppMotion {
  const AppMotion._();
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration base = Duration(milliseconds: 300);
  static const Duration slow = Duration(milliseconds: 560);
  static const Duration countUp = Duration(milliseconds: 900);
  static const Duration themeReveal = Duration(milliseconds: 170);
  /// Radius progress of the reference light-to-dark reveal, fitted to 60 fps frames (RMS error 0.016).
  static const Curve themeRevealCurve = Cubic(0.8, 0.5, 0.7, 0.8);
  static const Duration toast = Duration(milliseconds: 4200);
  static const Curve standard = Curves.easeOutCubic;
  static const Curve emphasized = Cubic(0.2, 0.0, 0.0, 1.0);
  static const Curve spring = Curves.easeOutBack;
}

/// Breakpoints used by every responsive layout.
class AppBreakpoints {
  const AppBreakpoints._();
  static const double compact = 768;
  /// Below this the floating bar needs the bottom tab bar: the full top pill no longer fits.
  static const double shellCompact = 1000;
  static const double medium = 1100;
  static const double wide = 1440;
  /// Width from which the top bar shows the full search field and pill labels without overflowing.
  static const double shellWide = 1600;

  /// A short, wide viewport — a phone or small tablet in landscape.
  /// Wide enough for side-by-side arrangements, but too short for the
  /// floating bottom navigation to coexist with the content. Surfaces
  /// use this to switch to their landscape arrangement without any
  /// orientation lock: portrait tablets (tall, equally wide) do not
  /// match, so portrait layouts are never affected.
  static bool isShortWide(Size size) =>
      size.width >= compact && size.height < compact;
}
