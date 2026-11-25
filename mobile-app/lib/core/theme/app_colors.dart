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
  static Color get canvas => dark ? const Color(0xFF0E0F11) : Color(0xFFE6E8E1); // warm off-white with faint sage cast
  static Color get panel => dark ? const Color(0xFF18191C) : Color(0xFFF4F5F2); // clean white card surfaces
  static Color get elevated => dark ? const Color(0xFF202124) : Color(0xFFFBFBFA); // pale gray card sub-surface
  static Color get borderline => dark ? const Color(0xFF2A2B2F) : Color(0xFFDCDED7); // subtle 1px divider
  static Color get borderSubtle => dark ? const Color(0xFF222327) : Color(0xFFE3E5DE);

  // Surface Aliases for backward compatibility
  static Color get background => canvas;
  static Color get surface => panel;
  static Color get surfaceLight => elevated;
  static Color get surfaceCard => panel;
  static Color get surfaceDark => dark ? const Color(0xFF050506) : Color(0xFF0A0A0A); // inverted dark charcoal emphasis
  static Color get border => borderline;
  static Color get borderLight => borderSubtle;

  // Typography Tokens
  static Color get ink => dark ? const Color(0xFFF4F4F1) : Color(0xFF0A0A0A); // primary charcoal
  static Color get textPrimary => ink;
  static Color get textSecondary => dark ? const Color(0xFFC2C1BA) : Color(0xFF4A4B47); // medium charcoal / readable secondary
  static Color get textMuted => dark ? const Color(0xFF9A9992) : Color(0xFF6F706B); // muted metadata
  static Color get muted => Color(0xFF6E6D68); // alias for backward compatibility
  static Color get dim => dark ? const Color(0xFF7C7B75) : Color(0xFF8E8F89); // tiny muted metadata
  static Color get textDisabled => dark ? const Color(0xFF55544F) : Color(0xFFBDBCAF);
  static Color get textOnDark => Color(0xFFFFFFFF);
  static Color get textOnDarkMuted => Color(0xFFA1A1AA);

  // Operational Action & Status Tokens
  static Color get cobalt => Color(0xFF2563EB); // B2B SaaS cobalt
  static Color get emerald => Color(0xFF16A34A); // B2B SaaS emerald
  static Color get amber => Color(0xFFD97706); // B2B SaaS amber
  static Color get crimson => Color(0xFFDC2626); // B2B SaaS crimson

  // Brand & Action Aliases
  static Color get primary => dark ? const Color(0xFFF4F4F1) : Color(0xFF0A0A0A); // black for primary CTA
  static Color get primaryDark => dark ? const Color(0xFFFFFFFF) : Color(0xFF000000);
  static Color get primaryHover => dark ? const Color(0xFFDDDDD8) : Color(0xFF2E2E2E);
  static Color get primaryTextOn => dark ? const Color(0xFF111111) : Color(0xFFFFFFFF);

  // Pill States
  static Color get pillActiveBg => dark ? const Color(0xFFF4F4F1) : Color(0xFF1A1A1A); // black pill for active
  static Color get pillActiveFg => dark ? const Color(0xFF111111) : Color(0xFFFFFFFF);
  static Color get pillInactiveBg => dark ? const Color(0xFF26272A) : Color(0xFFDFE1DA); // muted gray pill for inactive
  static Color get pillInactiveFg => dark ? const Color(0xFFC2C1BA) : Color(0xFF57564F);

  // Severity Badges (Light Mode)
  static Color get sev1Red => crimson;
  static Color get sev1RedDark => dark ? const Color(0xFFFCA5A5) : Color(0xFF991B1B);
  static Color get sev1RedGlow => dark ? const Color(0x33DC2626) : Color(0xFFFEE2E2); // light red background tint

  static Color get sev2Amber => amber;
  static Color get sev2AmberDark => dark ? const Color(0xFFFCD34D) : Color(0xFF92400E);
  static Color get sev2AmberGlow => dark ? const Color(0x33D97706) : Color(0xFFFEF3C7); // light amber background tint
  static Color get amberDark => dark ? const Color(0xFFFCD34D) : Color(0xFF78350F);

  static Color get sev3Blue => cobalt;
  static Color get sev3BlueDark => dark ? const Color(0xFF93C5FD) : Color(0xFF1E40AF);
  static Color get sev3BlueGlow => dark ? const Color(0x332563EB) : Color(0xFFDBEAFE); // light blue background tint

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
  static Color get borderStrong => dark ? const Color(0xFF3A3B40) : Color(0xFFD4D3CB);
  static Color get cobaltLight => Color(0xFF60A5FA);
  static Color get crimsonLight => Color(0xFFF87171);
  static Color get surfaceSunken => dark ? const Color(0xFF151618) : Color(0xFFE0E2DB);
  static Color get sev3BlueSoft => dark ? const Color(0x552563EB) : Color(0xFFBFDBFE);
  static Color get violet => Color(0xFF8B5CF6);
  static Color get textOnDarkDim => Color(0xFF71717A);
  static Color get darkSurfaceHover => Color(0xFF2C2D30);
  static Color get darkSurfaceDeep => Color(0xFF141517);
  static Color get emeraldBright => Color(0xFF10B981);
  static Color get skyBlue => Color(0xFF0284C7);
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
  static Color get statusPurple => violet;
  static Color get accentCyan => skyBlue;
}
