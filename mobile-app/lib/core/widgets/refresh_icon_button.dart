import 'package:material_ui/material_ui.dart';
import '../theme/app_icons.dart';

/// Refresh control that really awaits the reload: it spins and ignores taps
/// while the reload runs, so the user always sees that the data is refreshing.
class RefreshIconButton extends StatefulWidget {
  final Future<void> Function() onRefresh;
  final String tooltip;
  final double size;
  final Color? color;

  const RefreshIconButton({
    super.key,
    required this.onRefresh,
    this.tooltip = 'Refresh',
    this.size = 18,
    this.color,
  });

  @override
  State<RefreshIconButton> createState() => _RefreshIconButtonState();
}

class _RefreshIconButtonState extends State<RefreshIconButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin =
      AnimationController(vsync: this, duration: const Duration(seconds: 1));
  bool _busy = false;

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _busy = true);
    _spin.repeat();
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) {
        _spin.stop();
        _spin.reset();
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: widget.tooltip,
        onPressed: _busy ? null : _run,
        icon: RotationTransition(
          turns: _spin,
          child: Icon(AppIcons.refresh, size: widget.size, color: widget.color),
        ),
      );
}
