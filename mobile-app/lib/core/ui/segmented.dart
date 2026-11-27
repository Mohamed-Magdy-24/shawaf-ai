import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Segmented control with a sliding active pill (Everyone / Mine, Board / List, 6 weeks / 12 weeks).
class Segmented<T> extends StatelessWidget {
  final List<T> options;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T> onChanged;
  final IconData? Function(T)? icon;

  const Segmented({super.key, required this.options, required this.selected, required this.label, required this.onChanged, this.icon});

  @override
  Widget build(BuildContext context) {
    final i = options.indexOf(selected);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: AppColors.elevated, borderRadius: AppRadius.pillAll, boxShadow: AppShadows.card),
      child: IntrinsicHeight(
        child: Stack(children: [
          Positioned.fill(
            child: LayoutBuilder(builder: (context, c) {
              final w = c.maxWidth / options.length;
              return AnimatedAlign(
                duration: AppMotion.base,
                curve: AppMotion.emphasized,
                alignment: Alignment(options.length == 1 ? 0 : -1 + 2 * (i / (options.length - 1)), 0),
                child: Container(width: w, decoration: BoxDecoration(color: AppColors.panel, borderRadius: AppRadius.pillAll, boxShadow: AppShadows.card)),
              );
            }),
          ),
          Row(mainAxisSize: MainAxisSize.min, children: [
            for (final o in options)
              Expanded(
                child: Pressable(
                  onTap: () => onChanged(o),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                      if (icon?.call(o) != null) ...[Icon(icon!(o), size: 15, color: o == selected ? AppColors.ink : AppColors.textMuted), const SizedBox(width: 6)],
                      Text(label(o), style: AppTypography.labelLarge.copyWith(fontSize: 12.5, color: o == selected ? AppColors.ink : AppColors.textMuted, fontWeight: o == selected ? FontWeight.w600 : FontWeight.w500)),
                    ])),
                  ),
                ),
              ),
          ]),
        ]),
      ),
    );
  }
}

/// Filter pill: black when active, soft when not.
class FilterPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final int? count;
  const FilterPill({super.key, required this.label, required this.active, required this.onTap, this.count});

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppMotion.base,
        curve: AppMotion.standard,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(
          color: active ? AppColors.pillActiveBg : AppColors.elevated,
          borderRadius: AppRadius.pillAll,
          boxShadow: active ? AppShadows.button : AppShadows.card,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: AppTypography.labelLarge.copyWith(fontSize: 12.5, color: active ? AppColors.pillActiveFg : AppColors.textSecondary, fontWeight: FontWeight.w500)),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text('$count', style: AppTypography.labelSmall.copyWith(fontSize: 11, color: active ? AppColors.pillActiveFg.withValues(alpha: 0.7) : AppColors.textMuted)),
          ],
        ]),
      ),
    );
  }
}

class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  const Pressable({super.key, required this.child, required this.onTap});
  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _hover = false;
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down ? 0.96 : (_hover ? 1.02 : 1),
          duration: AppMotion.fast,
          curve: AppMotion.standard,
          child: widget.child,
        ),
      ),
    );
  }
}
