import 'dart:async';
import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Dark pill toast at the bottom centre with an optional Undo action.
/// Only one toast is visible; a new one replaces the old.
class AppToast {
  AppToast._();
  static OverlayEntry? _entry;
  static Timer? _timer;

  static void show(BuildContext context, String message, {String? actionLabel, VoidCallback? onAction, IconData icon = AppIcons.checkRounded, Duration? duration}) {
    dismiss();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    late final OverlayEntry entry;
    entry = OverlayEntry(builder: (_) => _ToastView(message: message, icon: icon, actionLabel: actionLabel, onAction: () {
      onAction?.call();
      dismiss();
    }));
    _entry = entry;
    overlay.insert(entry);
    _timer = Timer(duration ?? AppMotion.toast, dismiss);
  }

  static void dismiss() {
    _timer?.cancel();
    _entry?.remove();
    _entry = null;
  }
}

class _ToastView extends StatelessWidget {
  final String message;
  final IconData icon;
  final String? actionLabel;
  final VoidCallback onAction;
  const _ToastView({required this.message, required this.icon, required this.actionLabel, required this.onAction});

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 28,
      child: Center(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: AppMotion.base,
          curve: AppMotion.spring,
          builder: (context, v, child) => Opacity(opacity: v.clamp(0.0, 1.0), child: Transform.translate(offset: Offset(0, (1 - v) * 28), child: child)),
          child: Material(
            color: AppColors.transparent,
            child: Container(
              key: const Key('app-toast'),
              constraints: const BoxConstraints(maxWidth: 560),
              padding: const EdgeInsets.fromLTRB(18, 10, 10, 10),
              decoration: BoxDecoration(color: AppColors.fixedInk, borderRadius: AppRadius.pillAll, boxShadow: AppShadows.floating, border: Border.all(color: AppColors.onDarkLine)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 16, color: AppColors.onInk.withValues(alpha: 0.7)),
                const SizedBox(width: 10),
                Flexible(child: Text(message, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.bodyMedium.copyWith(color: AppColors.onInk, fontSize: 13))),
                if (actionLabel != null) ...[
                  const SizedBox(width: 14),
                  GestureDetector(
                    onTap: onAction,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(color: AppColors.onDarkFaint, borderRadius: AppRadius.pillAll),
                        child: Text(actionLabel!, style: AppTypography.labelLarge.copyWith(color: AppColors.onInk, fontSize: 12)),
                      ),
                    ),
                  ),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
