import 'package:material_ui/material_ui.dart';
import 'press_scale.dart';
import '../theme/app_theme.dart';

/// The base surface of the design language: a large-radius soft card on the canvas.
/// [inverted] makes the black emphasis card (hero KPI, "next up").
class SoftCard extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool inverted;
  final VoidCallback? onTap;
  final double radius;
  final Color? color;
  final bool shadow;

  const SoftCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.inverted = false,
    this.onTap,
    this.radius = AppRadius.card,
    this.color,
    this.shadow = true,
  });

  @override
  State<SoftCard> createState() => _SoftCardState();
}

class _SoftCardState extends State<SoftCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.color ??
        (widget.inverted ? AppColors.surfaceDark : AppColors.panel);
    final clickable = widget.onTap != null;
    final card = AnimatedContainer(
      duration: AppMotion.base,
      curve: AppMotion.standard,
      transform: Matrix4.translationValues(0, clickable && _hover ? -3 : 0, 0),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(
          color: widget.inverted
              ? (AppColors.dark ? AppColors.borderline : AppColors.transparent)
              : (AppColors.dark
                  ? AppColors.borderSubtle
                  : AppColors.cardEdgeLight),
        ),
        boxShadow: widget.shadow
            ? (_hover && clickable ? AppShadows.floating : AppShadows.card)
            : null,
      ),
      padding: widget.padding,
      child: widget.child,
    );
    if (!clickable) return card;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: PressScale(
          scale: 0.985,
          child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: card)),
    );
  }
}
