import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Animates a number from its previous value to [value]. Used for every KPI figure.
class CountUp extends StatelessWidget {
  final num value;
  final TextStyle? style;
  final String Function(num)? format;
  final String prefix;
  final String suffix;

  const CountUp({super.key, required this.value, this.style, this.format, this.prefix = '', this.suffix = ''});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: value.toDouble()),
      duration: AppMotion.countUp,
      curve: AppMotion.emphasized,
      builder: (context, v, _) {
        final shown = value is int ? v.round() : v;
        final text = format != null ? format!(shown) : (value is int ? shown.toString() : (shown as double).toStringAsFixed(1));
        return Text('$prefix$text$suffix', style: style);
      },
    );
  }
}
