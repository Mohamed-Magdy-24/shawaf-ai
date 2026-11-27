import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import '../config/app_config.dart';
import 'package:flutter/rendering.dart';
import '../theme/app_effects.dart';
import '../theme/app_theme.dart';
import '../theme/theme_controller.dart';

/// Wraps the app. [toggleWithReveal] snapshots the current screen, switches the palette and
/// lets the new theme grow out of the toggle button as a circle over the old snapshot.
class ThemeReveal extends StatefulWidget {
  final Widget child;
  const ThemeReveal({super.key, required this.child});

  static final GlobalKey boundaryKey = GlobalKey();
  static _ThemeRevealState? _state;

  static Future<void> toggleWithReveal(Offset origin) async =>
      _state?._run(origin);

  @override
  State<ThemeReveal> createState() => _ThemeRevealState();
}

class _ThemeRevealState extends State<ThemeReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this,
      duration: AppConfig.themeRevealOverride ?? AppMotion.themeReveal);
  ui.Image? _old;
  Offset _origin = Offset.zero;

  @override
  void initState() {
    super.initState();
    ThemeReveal._state = this;
  }

  @override
  void dispose() {
    if (ThemeReveal._state == this) ThemeReveal._state = null;
    _c.dispose();
    _old?.dispose();
    super.dispose();
  }

  Future<void> _run(Offset origin) async {
    if (_c.isAnimating) return;
    final boundary = ThemeReveal.boundaryKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (boundary == null) {
      await ThemeController.instance.toggle();
      return;
    }
    final image =
        await boundary.toImage(pixelRatio: View.of(context).devicePixelRatio);
    setState(() {
      _old = image;
      _origin = origin;
    });
    await ThemeController.instance.toggle();
    await WidgetsBinding.instance.endOfFrame;
    await _c.forward(from: 0);
    if (!mounted) return;
    setState(() {
      _old?.dispose();
      _old = null;
    });
    _c.reset();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
        textDirection: TextDirection.ltr,
        fit: StackFit.expand,
        children: [
          RepaintBoundary(key: ThemeReveal.boundaryKey, child: widget.child),
          if (_old != null)
            IgnorePointer(
              child: AnimatedBuilder(
                animation: _c,
                builder: (context, _) {
                  final size = MediaQuery.maybeOf(context)?.size ??
                      View.of(context).physicalSize /
                          View.of(context).devicePixelRatio;
                  final far = [
                    (Offset.zero - _origin).distance,
                    (Offset(size.width, 0) - _origin).distance,
                    (Offset(0, size.height) - _origin).distance,
                    (Offset(size.width, size.height) - _origin).distance,
                  ].reduce((a, b) => a > b ? a : b);
                  final radius =
                      far * AppMotion.themeRevealCurve.transform(_c.value);
                  return ClipPath(
                    clipper: _HoleClipper(_origin, radius),
                    child: RawImage(
                        image: _old,
                        fit: BoxFit.fill,
                        width: size.width,
                        height: size.height),
                  );
                },
              ),
            ),
        ]);
  }
}

class _HoleClipper extends CustomClipper<Path> {
  final Offset center;
  final double radius;
  _HoleClipper(this.center, this.radius);

  @override
  Path getClip(Size size) => Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addOval(Rect.fromCircle(center: center, radius: radius)));

  @override
  bool shouldReclip(_HoleClipper o) => o.radius != radius || o.center != center;
}
