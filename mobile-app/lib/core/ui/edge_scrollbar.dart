import 'package:material_ui/material_ui.dart';
import '../theme/app_colors.dart';

/// Scrollbars are hidden everywhere unless the mouse is right at the scrollable's right edge.
/// They paint over the content and never take layout space. Touch devices keep their own behavior.
class EdgeScrollBehavior extends MaterialScrollBehavior {
  const EdgeScrollBehavior();

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    if (details.direction != AxisDirection.down && details.direction != AxisDirection.up) {
      return child;
    }
    switch (getPlatform(context)) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return child;
      case TargetPlatform.linux:
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
        return _EdgeScrollbar(controller: details.controller, child: child);
    }
  }
}

class _EdgeScrollbar extends StatefulWidget {
  final ScrollController? controller;
  final Widget child;
  const _EdgeScrollbar({required this.controller, required this.child});
  @override
  State<_EdgeScrollbar> createState() => _EdgeScrollbarState();
}

class _EdgeScrollbarState extends State<_EdgeScrollbar> {
  static const double _edge = 28;
  bool _near = false;

  void _set(bool v) {
    if (v != _near && mounted) setState(() => _near = v);
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).scrollbarTheme;
    return LayoutBuilder(
        builder: (context, box) => MouseRegion(
            onHover: (e) => _set(e.localPosition.dx >= box.maxWidth - _edge),
            onExit: (_) => _set(false),
            child: ScrollbarTheme(
                data: base.copyWith(
                    thumbColor: _near ? base.thumbColor : WidgetStatePropertyAll(AppColors.transparent)),
                child: Scrollbar(
                    controller: widget.controller,
                    thumbVisibility: _near,
                    trackVisibility: false,
                    interactive: _near,
                    child: widget.child))));
  }
}
