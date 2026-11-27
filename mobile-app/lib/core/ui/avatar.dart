import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Round initials avatar. Initials come from the real name; colour is derived from it.
class InitialsAvatar extends StatelessWidget {
  final String name;
  final double size;
  final bool dark;
  const InitialsAvatar({super.key, required this.name, this.size = 32, this.dark = false});

  static String initialsOf(String name) {
    final parts = name.trim().split(RegExp(r'[\s._-]+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, parts.first.length >= 2 ? 2 : 1).toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final bg = dark ? AppColors.ink : AppColors.pillInactiveBg;
    final fg = dark ? AppColors.onInk : AppColors.textSecondary;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle, border: Border.all(color: dark ? AppColors.ink : AppColors.panel, width: 2)),
      child: Text(initialsOf(name), style: AppTypography.labelSmall.copyWith(fontSize: size * 0.34, color: fg, fontWeight: FontWeight.w600)),
    );
  }
}
