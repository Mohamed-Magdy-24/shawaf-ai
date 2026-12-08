import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Right-hand detail drawer: slides in over a dimmed page, closes on scrim tap or the X button.
Future<T?> showSideDrawer<T>(BuildContext context,
    {required String title,
    String? subtitle,
    ValueListenable<String>? titleListenable,
    ValueListenable<String>? subtitleListenable,
    required Widget Function(BuildContext) builder,
    double width = 440}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: AppColors.scrim,
    transitionDuration: AppMotion.slow,
    pageBuilder: (ctx, a, b) {
      final w = MediaQuery.of(ctx).size.width;
      final dw = w < AppBreakpoints.compact ? w : width;
      return Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: EdgeInsets.all(w < AppBreakpoints.compact ? 0 : 10),
          child: Material(
            color: AppColors.panel,
            elevation: 0,
            borderRadius: BorderRadius.circular(
                w < AppBreakpoints.compact ? 0 : AppRadius.card),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: dw,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 22, 16, 8),
                      child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    ValueListenableBuilder<String>(
                                        valueListenable: titleListenable ??
                                            ValueNotifier(title),
                                        builder: (_, t, __) => Text(t,
                                            style: AppTypography.headlineMedium
                                                .copyWith(fontSize: 20))),
                                    if (subtitle != null)
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(top: 2),
                                          child: ValueListenableBuilder<String>(
                                              valueListenable:
                                                  subtitleListenable ??
                                                      ValueNotifier(subtitle),
                                              builder: (_, t, __) => Text(t,
                                                  style: AppTypography.bodySmall
                                                      .copyWith(
                                                          color: AppColors
                                                              .textMuted)))),
                                  ]),
                            ),
                            IconButton(
                                key: const Key('drawer-close'),
                                onPressed: () => Navigator.of(ctx).pop(),
                                icon:
                                    const Icon(AppIcons.closeRounded, size: 20)),
                          ]),
                    ),
                    Expanded(child: builder(ctx)),
                  ]),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (ctx, a, b, child) {
      final curved = CurvedAnimation(
          parent: a,
          curve: AppMotion.emphasized,
          reverseCurve: Curves.easeInCubic);
      return SlideTransition(
          position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
              .animate(curved),
          child: FadeTransition(opacity: a, child: child));
    },
  );
}
