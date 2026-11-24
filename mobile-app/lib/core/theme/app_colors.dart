import 'package:flutter/material.dart';

/// Light, dense B2B SaaS planner palette for Shawaf AI.
/// Canvas: warm off-white (#F5F4F0, faint sage cast).
/// Cards: white (#FFFFFF) or pale gray (#F9F9F7).
/// Dividers: thin subtle 1px (#E5E4DE).
/// Text: charcoal (#1A1A1A), secondary (#57564F), muted (#6E6D68), tiny metadata (#8C8B85).
/// Emphasis: inverted dark charcoal (#1C1D1F).
class AppColors {
  const AppColors._();

  // Canvas & Surfaces (Warm off-white B2B SaaS Planner)
  static const Color canvas = Color(0xFFF5F4F0); // warm off-white with faint sage cast
  static const Color panel = Color(0xFFFFFFFF); // clean white card surfaces
  static const Color elevated = Color(0xFFF9F9F7); // pale gray card sub-surface
  static const Color borderline = Color(0xFFE5E4DE); // subtle 1px divider
  static const Color borderSubtle = Color(0xFFECEBE6);

  // Surface Aliases for backward compatibility
  static const Color background = canvas;
  static const Color surface = panel;
  static const Color surfaceLight = elevated;
  static const Color surfaceCard = panel;
  static const Color surfaceDark = Color(0xFF1C1D1F); // inverted dark charcoal emphasis
  static const Color border = borderline;
  static const Color borderLight = borderSubtle;

  // Typography Tokens
  static const Color ink = Color(0xFF1A1A1A); // primary charcoal
  static const Color textPrimary = ink;
  static const Color textSecondary = Color(0xFF57564F); // medium charcoal / readable secondary
  static const Color textMuted = Color(0xFF6E6D68); // muted metadata
  static const Color muted = Color(0xFF6E6D68); // alias for backward compatibility
  static const Color dim = Color(0xFF8C8B85); // tiny muted metadata
  static const Color textDisabled = Color(0xFFBDBCAF);
  static const Color textOnDark = Color(0xFFFFFFFF);
  static const Color textOnDarkMuted = Color(0xFFA1A1AA);

  // Operational Action & Status Tokens
  static const Color cobalt = Color(0xFF2563EB); // B2B SaaS cobalt
  static const Color emerald = Color(0xFF16A34A); // B2B SaaS emerald
  static const Color amber = Color(0xFFD97706); // B2B SaaS amber
  static const Color crimson = Color(0xFFDC2626); // B2B SaaS crimson

  // Brand & Action Aliases
  static const Color primary = Color(0xFF1A1A1A); // black for primary CTA
  static const Color primaryDark = Color(0xFF000000);
  static const Color primaryHover = Color(0xFF2E2E2E);
  static const Color primaryTextOn = Color(0xFFFFFFFF);

  // Pill States
  static const Color pillActiveBg = Color(0xFF1A1A1A); // black pill for active
  static const Color pillActiveFg = Color(0xFFFFFFFF);
  static const Color pillInactiveBg = Color(0xFFEAE9E4); // muted gray pill for inactive
  static const Color pillInactiveFg = Color(0xFF57564F);

  // Severity Badges (Light Mode)
  static const Color sev1Red = crimson;
  static const Color sev1RedDark = Color(0xFF991B1B);
  static const Color sev1RedGlow = Color(0xFFFEE2E2); // light red background tint

  static const Color sev2Amber = amber;
  static const Color sev2AmberDark = Color(0xFF92400E);
  static const Color sev2AmberGlow = Color(0xFFFEF3C7); // light amber background tint
  static const Color amberDark = Color(0xFF78350F);

  static const Color sev3Blue = cobalt;
  static const Color sev3BlueDark = Color(0xFF1E40AF);
  static const Color sev3BlueGlow = Color(0xFFDBEAFE); // light blue background tint

  static const Color successGreen = emerald;
  static const Color successDark = Color(0xFF14532D);
  static const Color successGlow = Color(0xFFDCFCE7); // light green background tint

  // Overlays
  static const Color overlayDark = Color(0x66000000);
  static const Color transparent = Colors.transparent;

  // Palette entries used by feature screens (previously inline literals).
  static const Color mintOnDark = Color(0xFF34D399);
  static const Color darkBorder = Color(0xFF3F3F46);
  static const Color sev1RedSoft = Color(0xFFFECACA);
  static const Color successSoft = Color(0xFFBBF7D0);
  static const Color darkSurfaceRaised = Color(0xFF27272A);
  static const Color sev2AmberSoft = Color(0xFFFDE68A);
  static const Color textOnDarkSecondary = Color(0xFFD4D4D8);
  static const Color borderStrong = Color(0xFFD4D3CB);
  static const Color cobaltLight = Color(0xFF60A5FA);
  static const Color crimsonLight = Color(0xFFF87171);
  static const Color surfaceSunken = Color(0xFFEDECE6);
  static const Color sev3BlueSoft = Color(0xFFBFDBFE);
  static const Color violet = Color(0xFF8B5CF6);
  static const Color textOnDarkDim = Color(0xFF71717A);
  static const Color darkSurfaceHover = Color(0xFF2C2D30);
  static const Color darkSurfaceDeep = Color(0xFF141517);
  static const Color emeraldBright = Color(0xFF10B981);
  static const Color skyBlue = Color(0xFF0284C7);
  static const Color shadowFaint = Color(0x06000000);
  static const Color shadowSoft = Color(0x10000000);

  // Status and surface aliases formerly in core/constants/app_colors.dart (merged here).
  static const Color surfaceCanvas = canvas;
  static const Color surfacePanel = panel;
  static const Color surfaceRaised = elevated;
  static const Color statusCritical = crimson;
  static const Color statusWarning = amber;
  static const Color statusNormal = emerald;
  static const Color statusInfo = cobalt;
  static const Color statusStale = textMuted;
  static const Color statusPurple = violet;
  static const Color accentCyan = skyBlue;
}
