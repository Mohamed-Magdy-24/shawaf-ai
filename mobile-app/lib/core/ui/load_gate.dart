import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// The one loading pattern for a screen or region: nothing of the content is built until [ready],
/// a quiet progress ring fades in only if loading takes longer than [delay] (so fast loads never
/// flash), and the content fades in when the data is there.
class LoadGate extends StatelessWidget {
  final bool ready;
  final Widget child;
  final Duration delay;
  const LoadGate({super.key, required this.ready, required this.child, this.delay = const Duration(milliseconds: 200)});

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: AppMotion.base,
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: ready
          ? KeyedSubtree(key: const ValueKey('load-gate-content'), child: child)
          : _Loading(key: const ValueKey('load-gate-loading'), delay: delay),
    );
  }
}

class _Loading extends StatefulWidget {
  final Duration delay;
  const _Loading({super.key, required this.delay});
  @override
  State<_Loading> createState() => _LoadingState();
}

class _LoadingState extends State<_Loading> {
  bool _show = false;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(widget.delay, () {
      if (mounted) setState(() => _show = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.canvas,
      child: Center(
        child: AnimatedOpacity(
          opacity: _show ? 1 : 0,
          duration: AppMotion.base,
          child: Semantics(
            label: 'Loading',
            child: SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.5, color: AppColors.ink)),
          ),
        ),
      ),
    );
  }
}
