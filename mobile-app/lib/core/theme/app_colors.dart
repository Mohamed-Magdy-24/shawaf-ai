import 'package:material_ui/material_ui.dart';

/// Light, dense B2B SaaS planner palette for Shawaf AI.
/// Canvas: warm off-white (#F5F4F0, faint sage cast).
/// Cards: white (#FFFFFF) or pale gray (#F9F9F7).
/// Dividers: thin subtle 1px (#E5E4DE).
/// Text: charcoal (#1A1A1A), secondary (#57564F), muted (#6E6D68), tiny metadata (#8C8B85).
/// Emphasis: inverted dark charcoal (#1C1D1F).
class AppColors {
  // Fixed overlay and emphasis tokens (identical in light and dark).
  // Inverse emphasis surfaces: near-black in light, near-white in dark. Content on them uses onInk.
  static Color get fixedInk => dark ? const Color(0xFFEAECE7) : const Color(0xFF0A0A0A);
  static const Color scrim = Color(0x66000000);
  static const Color scrimLight = Color(0x4D000000);
  static const Color mediaScrim = Color(0xCC000000);
  static const Color scrimStrong = Color(0xB3000000);
  /// Fixed foreground/background over camera media: never inverts with the theme.
  static const Color mediaForeground = Color(0xFFFFFFFF);
  static const Color mediaBackground = Color(0xFF000000);
  /// The only red in the app: marks a person with an open violation on live video. The rest stays black, white and grey.
  static const Color violationMark = Color(0xFFD92D20);
  static Color get onDarkFaint => dark ? const Color(0x260A0C0C) : const Color(0x26FFFFFF);
  static Color get onDarkLine => dark ? const Color(0x220A0C0C) : const Color(0x22FFFFFF);
  static const Color cardEdgeLight = Color(0x80FFFFFF);

  const AppColors._();

  /// Current palette. Flipped by ThemeController; every token below reads it.
  static bool dark = false;

  // Canvas & Surfaces (Warm off-white B2B SaaS Planner)
  static Color get canvas => dark ? const Color(0xFF0A0C0C) : const Color(0xFFE6E8E1); // warm off-white with faint sage cast
  static Color get panel => dark ? const Color(0xFF181B1B) : const Color(0xFFF4F5F2); // clean white card surfaces
  static Color get elevated => dark ? const Color(0xFF202323) : const Color(0xFFFBFBFA); // pale gray card sub-surface
  static Color get borderline => dark ? const Color(0xFF2F3232) : const Color(0xFFC6C8C0); // subtle 1px divider
  static Color get borderSubtle => dark ? const Color(0xFF282B2B) : const Color(0xFFD2D4CC);

  // Surface Aliases for backward compatibility
  static Color get background => canvas;
  static Color get surface => panel;
  static Color get surfaceLight => elevated;
  static Color get surfaceCard => panel;
  static Color get surfaceDark => dark ? const Color(0xFFEAECE7) : const Color(0xFF0A0A0A); // inverse emphasis surface
  static Color get border => borderline;
  static Color get borderLight => borderSubtle;

  // Typography Tokens
  /// Glyph and text colour on a surface filled with [ink]: white in light mode, black in dark mode.
  static Color get onInk54 => onInk.withValues(alpha: 0.62); // 0.54 measured 4.02:1 on ink in dark mode
  static Color get onInk60 => onInk.withValues(alpha: 0.6);
  static Color get onInk70 => onInk.withValues(alpha: 0.7);
  static Color get onInk => dark ? const Color(0xFF0A0C0C) : const Color(0xFFFFFFFF);
  static Color get ink => dark ? const Color(0xFFEAECE7) : const Color(0xFF0A0A0A); // primary charcoal
  static Color get textPrimary => ink;
  static Color get textSecondary => dark ? const Color(0xFFCDCFCA) : const Color(0xFF4A4B47); // medium charcoal / readable secondary
  static Color get textMuted => dark ? const Color(0xFFAEB0AB) : const Color(0xFF5A5B56); // >=4.5:1 on canvas/panel/sunken in light mode // muted metadata
  static Color get muted => textMuted; // alias for backward compatibility
  static Color get dim => dark ? const Color(0xFF93958F) : const Color(0xFF62635E); // >=4.5:1 on canvas/panel/sunken in light mode // tiny muted metadata
  static Color get textDisabled => dark ? const Color(0xFF6B6D69) : const Color(0xFF8E8F87);
  static Color get textOnDark => onInk;
  static Color get textOnDarkMuted => dark ? const Color(0xFF4A4B47) : const Color(0xFFA1A1AA);

  // Operational Action & Status Tokens
  static Color get cobalt => dark ? const Color(0xFFD3D5D0) : const Color(0xFF3B3C39); // neutral charcoal accent (no blue in the theme)
  static Color get emerald => ink; // black and white only: success reads by icon and label, never by hue
  static Color get amber => textSecondary; // caution is a mid grey plus an icon
  static Color get crimson => ink; // errors are the strongest ink plus an icon and text

  // Brand & Action Aliases
  static Color get primary => dark ? const Color(0xFFEAECE7) : const Color(0xFF0A0A0A); // black for primary CTA
  static Color get primaryDark => dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
  static Color get primaryHover => dark ? const Color(0xFFDDDDD8) : const Color(0xFF2E2E2E);
  static Color get primaryTextOn => dark ? const Color(0xFF111111) : const Color(0xFFFFFFFF);

  /// A disabled button fades its fill and keeps its label fully opaque, so the label stays readable (4.5:1 or better).
  static const double disabledFillAlpha = 0.6;

  // Pill States
  static Color get pillActiveBg => dark ? const Color(0xFFEAECE7) : const Color(0xFF1A1A1A); // black pill for active
  static Color get pillActiveFg => dark ? const Color(0xFF111111) : const Color(0xFFFFFFFF);
  static Color get pillInactiveBg => dark ? const Color(0xFF1D1F1F) : const Color(0xFFDFE1DA); // muted gray pill for inactive
  static Color get pillInactiveFg => dark ? const Color(0xFFCDCFCA) : const Color(0xFF57564F);

  // Severity Badges (Light Mode)
  static Color get sev1Red => crimson;
  static Color get sev1RedDark => ink;
  static Color get sev1RedGlow => pillInactiveBg;

  static Color get sev2Amber => amber;
  static Color get sev2AmberDark => textSecondary;
  static Color get sev2AmberGlow => pillInactiveBg;
  static Color get amberDark => textSecondary;

  static Color get sev3Blue => cobalt;
  static Color get sev3BlueDark => ink;
  static Color get sev3BlueGlow => dark ? const Color(0x33D6D5CE) : const Color(0xFFE3E5DE); // neutral tint

  static Color get successGreen => emerald;
  static Color get successDark => ink;
  static Color get successGlow => pillInactiveBg;

  // Overlays
  static Color get overlayDark => const Color(0x66000000);
  static Color get transparent => Colors.transparent;

  // Palette entries used by feature screens (previously inline literals).
  static Color get mintOnDark => dark ? const Color(0xFF4A4B47) : const Color(0xFFB4B6B2); // grey on the always-dark cards
  static Color get darkBorder => dark ? const Color(0xFFC9CBC5) : const Color(0xFF3F3F46);
  static Color get sev1RedSoft => borderStrong;
  static Color get successSoft => borderStrong;
  static Color get darkSurfaceRaised => dark ? const Color(0xFFD4D6D0) : const Color(0xFF27272A);
  static Color get sev2AmberSoft => borderStrong;
  static Color get textOnDarkSecondary => dark ? const Color(0xFF2E2F2C) : const Color(0xFFD4D4D8);
  static Color get borderStrong => dark ? const Color(0xFF3C4040) : const Color(0xFFB4B6AE);
  static Color get cobaltLight => const Color(0xFFB9B8B0);
  static Color get crimsonLight => const Color(0xFFEAECE7); // neutral light ink, no red
  static Color get surfaceSunken => dark ? const Color(0xFF0E1010) : const Color(0xFFE0E2DB);
  static Color get sev3BlueSoft => dark ? const Color(0x55D6D5CE) : const Color(0xFFD0D2CB);
  static Color get textOnDarkDim => const Color(0xFF71717A);
  static Color get darkSurfaceDeep => const Color(0xFF141517);
  static Color get shadowFaint => dark ? const Color(0x20000000) : const Color(0x06000000);
  static Color get shadowSoft => dark ? const Color(0x40000000) : const Color(0x10000000);

  // Status and surface aliases formerly in core/constants/app_colors.dart (merged here).
  static Color get surfaceCanvas => canvas;
  static Color get surfacePanel => panel;
  static Color get surfaceRaised => elevated;
  static Color get statusCritical => crimson;
  static Color get statusWarning => amber;
  static Color get statusNormal => emerald;
  static Color get statusInfo => cobalt;
  static Color get statusStale => textMuted;
}
