import 'package:material_ui/material_ui.dart';
import '../theme/app_spacing.dart';
import '../ui/soft_card.dart';

/// Legacy-compatible card API rendered with the shared soft-card surface so
/// every page uses one set of radius, shadow and color tokens.
/// `isDark: true` gives the inverted black emphasis card.
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? backgroundColor;
  final bool isDark;
  final VoidCallback? onTap;

  const AppCard({
    super.key,
    required this.child,
    this.padding = AppSpacing.p16,
    this.backgroundColor,
    this.isDark = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) => SoftCard(
        padding: padding,
        inverted: isDark,
        color: backgroundColor,
        onTap: onTap,
        child: child,
      );
}
