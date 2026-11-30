import 'package:material_ui/material_ui.dart';

/// A title with a control on its right. Below [stackBelow] logical pixels the
/// control drops under the title instead of squeezing it.
class AdaptiveHeader extends StatelessWidget {
  const AdaptiveHeader({super.key, required this.lead, required this.trailing, required this.trailingWidth, this.stackBelow = 560, this.crossAxisAlignment = CrossAxisAlignment.center});
  final Widget lead;
  final Widget trailing;
  final double trailingWidth;
  final double stackBelow;
  final CrossAxisAlignment crossAxisAlignment;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth < stackBelow) {
        return SizedBox(width: c.maxWidth, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          lead,
          const SizedBox(height: 12),
          SizedBox(width: c.maxWidth < trailingWidth ? c.maxWidth : trailingWidth, child: trailing),
        ]));
      }
      return Row(crossAxisAlignment: crossAxisAlignment, children: [Expanded(child: lead), SizedBox(width: trailingWidth, child: Align(alignment: Alignment.centerRight, child: trailing))]);
    });
  }
}
