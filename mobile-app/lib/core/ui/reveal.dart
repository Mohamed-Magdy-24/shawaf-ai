import 'dart:async';
import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Entrance animation used on every page block: fades in, rises a few pixels and sharpens
/// from a light blur. [index] staggers siblings.
class Reveal extends StatefulWidget {
  final Widget child;
  final int index;
  const Reveal({super.key, required this.child, this.index = 0});

  /// Wraps each block of a page so the blocks build in one after another.
  static List<Widget> stagger(List<Widget> blocks) => [
        for (var i = 0; i < blocks.length; i++) Reveal(index: i, child: blocks[i])
      ];

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: AppMotion.slow);
  late final Animation<double> _t = CurvedAnimation(parent: _c, curve: AppMotion.emphasized);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // Reduced motion: show the block at once.
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = 1;
      return;
    }
    _delay = Timer(Duration(milliseconds: 70 * widget.index.clamp(0, 12)), () {
      if (mounted) _c.forward();
    });
  }

  bool _started = false;
  Timer? _delay;

  @override
  void dispose() {
    _delay?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _t,
      child: widget.child,
      builder: (context, child) {
        final v = _t.value;
        final blur = (1 - v) * 3;
        Widget out = Opacity(
          opacity: v.clamp(0.0, 1.0),
          child: Transform.translate(offset: Offset(0, (1 - v) * 18), child: child),
        );
        if (blur > 0.2) {
          out = ImageFiltered(imageFilter: ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.decal), child: out);
        }
        return out;
      },
    );
  }
}
