import 'package:flutter/material.dart';

/// Light, dense B2B SaaS planner palette for Shawaf AI.
/// Canvas: warm off-white (#F5F4F0, faint sage cast).
/// Cards: white (#FFFFFF) or pale gray (#F9F9F7).
/// Dividers: thin subtle 1px (#E5E4DE).
/// Text: charcoal (#1A1A1A), secondary (#57564F), muted (#6E6D68), tiny metadata (#8C8B85).
/// Emphasis: inverted dark charcoal (#1C1D1F).
class AppColors {
  // Fixed overlay and emphasis tokens (identical in light and dark).
  static const Color fixedInk = Color(0xFF0A0A0A);
  static const Color scrim = Color(0x66000000);
  static const Color scrimLight = Color(0x4D000000);
  static const Color mediaScrim = Color(0xCC000000);
  static const Color onDarkFaint = Color(0x26FFFFFF);
  static const Color onDarkLine = Color(0x22FFFFFF);
  static const Color cardEdgeLight = Color(0x80FFFFFF);

  const AppColors._();

  /// Current palette. Flipped by ThemeController; every token below reads it.
  static bool dark = false;

  // Canvas & Surfaces (Warm off-white B2B SaaS Planner)
  static Color get canvas => dark ? const Color(0xFF0A0C0C) : Color(0xFFE6E8E1); // warm off-white with faint sage cast
  static Color get panel => dark ? const Color(0xFF121414) : Color(0xFFF4F5F2); // clean white card surfaces
  static Color get elevated => dark ? const Color(0xFF171919) : Color(0xFFFBFBFA); // pale gray card sub-surface
  static Color get borderline => dark ? const Color(0xFF222424) : Color(0xFFDCDED7); // subtle 1px divider
  static Color get borderSubtle => dark ? const Color(0xFF1B1D1D) : Color(0xFFE3E5DE);

  // Surface Aliases for backward compatibility
  static Color get background => canvas;
  static Color get surface => panel;
  static Color get surfaceLight => elevated;
  static Color get surfaceCard => panel;
  static Color get surfaceDark => dark ? const Color(0xFF030505) : Color(0xFF0A0A0A); // inverted dark charcoal emphasis
  static Color get border => borderline;
  static Color get borderLight => borderSubtle;

  // Typography Tokens
  static Color get ink => dark ? const Color(0xFFEAECE7) : Color(0xFF0A0A0A); // primary charcoal
  static Color get textPrimary => ink;
  static Color get textSecondary => dark ? const Color(0xFFB4B6B2) : Color(0xFF4A4B47); // medium charcoal / readable secondary
  static Color get textMuted => dark ? const Color(0xFF8A8C88) : Color(0xFF6F706B); // muted metadata
  static Color get muted => Color(0xFF6E6D68); // alias for backward compatibility
  static Color get dim => dark ? const Color(0xFF6A6C68) : Color(0xFF8E8F89); // tiny muted metadata
  static Color get textDisabled => dark ? const Color(0xFF474946) : Color(0xFFBDBCAF);
  static Color get textOnDark => Color(0xFFFFFFFF);
  static Color get textOnDarkMuted => Color(0xFFA1A1AA);

  // Operational Action & Status Tokens
  static Color get cobalt => dark ? const Color(0xFFD3D5D0) : Color(0xFF3B3C39); // neutral charcoal accent (no blue in the theme)
  static Color get emerald => Color(0xFF16A34A); // B2B SaaS emerald
  static Color get amber => Color(0xFFD97706); // B2B SaaS amber
  static Color get crimson => Color(0xFFDC2626); // B2B SaaS crimson

  // Brand & Action Aliases
  static Color get primary => dark ? const Color(0xFFEAECE7) : Color(0xFF0A0A0A); // black for primary CTA
  static Color get primaryDark => dark ? const Color(0xFFFFFFFF) : Color(0xFF000000);
  static Color get primaryHover => dark ? const Color(0xFFDDDDD8) : Color(0xFF2E2E2E);
  static Color get primaryTextOn => dark ? const Color(0xFF111111) : Color(0xFFFFFFFF);

  // Pill States
  static Color get pillActiveBg => dark ? const Color(0xFFEAECE7) : Color(0xFF1A1A1A); // black pill for active
  static Color get pillActiveFg => dark ? const Color(0xFF111111) : Color(0xFFFFFFFF);
  static Color get pillInactiveBg => dark ? const Color(0xFF1D1F1F) : Color(0xFFDFE1DA); // muted gray pill for inactive
  static Color get pillInactiveFg => dark ? const Color(0xFFB4B6B2) : Color(0xFF57564F);

  // Severity Badges (Light Mode)
  static Color get sev1Red => crimson;
  static Color get sev1RedDark => dark ? const Color(0xFFFCA5A5) : Color(0xFF991B1B);
  static Color get sev1RedGlow => dark ? const Color(0x33DC2626) : Color(0xFFFEE2E2); // light red background tint

  static Color get sev2Amber => amber;
  static Color get sev2AmberDark => dark ? const Color(0xFFFCD34D) : Color(0xFF92400E);
  static Color get sev2AmberGlow => dark ? const Color(0x33D97706) : Color(0xFFFEF3C7); // light amber background tint
  static Color get amberDark => dark ? const Color(0xFFFCD34D) : Color(0xFF78350F);

  static Color get sev3Blue => cobalt;
  static Color get sev3BlueDark => ink;
  static Color get sev3BlueGlow => dark ? const Color(0x33D6D5CE) : Color(0xFFE3E5DE); // neutral tint

  static Color get successGreen => emerald;
  static Color get successDark => dark ? const Color(0xFF86EFAC) : Color(0xFF14532D);
  static Color get successGlow => dark ? const Color(0x3316A34A) : Color(0xFFDCFCE7); // light green background tint

  // Overlays
  static Color get overlayDark => Color(0x66000000);
  static Color get transparent => Colors.transparent;

  // Palette entries used by feature screens (previously inline literals).
  static Color get mintOnDark => Color(0xFF34D399);
  static Color get darkBorder => Color(0xFF3F3F46);
  static Color get sev1RedSoft => dark ? const Color(0x55DC2626) : Color(0xFFFECACA);
  static Color get successSoft => dark ? const Color(0x5516A34A) : Color(0xFFBBF7D0);
  static Color get darkSurfaceRaised => Color(0xFF27272A);
  static Color get sev2AmberSoft => dark ? const Color(0x55D97706) : Color(0xFFFDE68A);
  static Color get textOnDarkSecondary => Color(0xFFD4D4D8);
  static Color get borderStrong => dark ? const Color(0xFF2E3030) : Color(0xFFD4D3CB);
  static Color get cobaltLight => Color(0xFFB9B8B0);
  static Color get crimsonLight => Color(0xFFF87171);
  static Color get surfaceSunken => dark ? const Color(0xFF0E1010) : Color(0xFFE0E2DB);
  static Color get sev3BlueSoft => dark ? const Color(0x55D6D5CE) : Color(0xFFD0D2CB);
  static Color get textOnDarkDim => Color(0xFF71717A);
  static Color get darkSurfaceDeep => Color(0xFF141517);
  static Color get shadowFaint => dark ? const Color(0x20000000) : Color(0x06000000);
  static Color get shadowSoft => dark ? const Color(0x40000000) : Color(0x10000000);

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
