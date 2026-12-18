import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Same call shape as [showDialog], with the app's entrance: the scrim fades in while the
/// dialog fades, rises and scales up slightly. Reduced motion shows it at once.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final scrim = Theme.of(context).brightness == Brightness.dark ? AppColors.scrimStrong : AppColors.scrim;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: scrim,
    transitionDuration: AppMotion.base,
    pageBuilder: (ctx, _, __) => SafeArea(child: Builder(builder: builder)),
    transitionBuilder: (ctx, anim, _, child) {
      if (MediaQuery.disableAnimationsOf(ctx)) return child;
      final t = CurvedAnimation(parent: anim, curve: AppMotion.emphasized, reverseCurve: Curves.easeIn);
      return FadeTransition(
        opacity: t,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 0.03), end: Offset.zero).animate(t),
          child: ScaleTransition(scale: Tween<double>(begin: 0.96, end: 1).animate(t), child: child),
        ),
      );
    },
  );
}
