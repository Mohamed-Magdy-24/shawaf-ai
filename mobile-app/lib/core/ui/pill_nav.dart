import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'press_scale.dart';
import '../theme/app_theme.dart';

class PillNavItem {
  final String label;
  final IconData icon;
  final int badge;
  const PillNavItem(this.label, this.icon, {this.badge = 0});
}

/// Pill row with a black indicator that slides and stretches to the selected item.
/// [selected] == -1 means no item is active (indicator hidden).
class PillNav extends StatelessWidget {
  final List<PillNavItem> items;
  final int selected;
  final ValueChanged<int> onSelect;
  final bool iconsOnly;
  final bool textOnly;
  const PillNav(
      {super.key,
      required this.items,
      required this.selected,
      required this.onSelect,
      this.iconsOnly = false,
      this.textOnly = false});

  static const double _h = 36, _pad = 14, _gap = 2, _iconW = 16, _iconGap = 7;

  double _textW(String s, BuildContext c) {
    final tp = TextPainter(
        text: TextSpan(
            text: s,
            style: AppTypography.labelLarge
                .copyWith(fontSize: 13, fontWeight: FontWeight.w600)),
        textDirection: TextDirection.ltr)
      ..layout();
    return tp.width;
  }

  @override
  Widget build(BuildContext context) {
    final widths = [
      for (final it in items)
        iconsOnly
            ? _h + 4
            : _pad * 2 +
                (textOnly ? 0 : _iconW + _iconGap) +
                _textW(it.label, context) +
                (it.badge > 0 ? 22 : 0)
    ];
    final lefts = <double>[];
    var x = 0.0;
    for (final w in widths) {
      lefts.add(x);
      x += w + _gap;
    }
    final total = x - _gap;
    return SizedBox(
      height: _h,
      width: total,
      child: Stack(children: [
        AnimatedPositioned(
          duration: AppMotion.base,
          curve: AppMotion.emphasized,
          left: selected >= 0 ? lefts[selected] : 0,
          width: selected >= 0 ? widths[selected] : 0,
          top: 0,
          bottom: 0,
          child: AnimatedOpacity(
            duration: AppMotion.fast,
            opacity: selected >= 0 ? 1 : 0,
            child: Container(
                key: const Key('nav-indicator'),
                decoration: BoxDecoration(
                    color: AppColors.pillActiveBg,
                    borderRadius: AppRadius.pillAll)),
          ),
        ),
        for (var i = 0; i < items.length; i++)
          Positioned(
            left: lefts[i],
            width: widths[i],
            top: 0,
            bottom: 0,
            child: _NavButton(
                item: items[i],
                active: i == selected,
                iconsOnly: iconsOnly,
                textOnly: textOnly,
                onTap: () => onSelect(i)),
          ),
      ]),
    );
  }
}

class _NavButton extends StatefulWidget {
  final PillNavItem item;
  final bool active;
  final bool iconsOnly;
  final bool textOnly;
  final VoidCallback onTap;
  const _NavButton(
      {required this.item,
      required this.active,
      required this.iconsOnly,
      required this.textOnly,
      required this.onTap});
  @override
  State<_NavButton> createState() => _NavButtonState();
}

class _NavButtonState extends State<_NavButton> {
  bool _hover = false;
  bool _focused = false;
  @override
  Widget build(BuildContext context) {
    final fg = widget.active
        ? AppColors.pillActiveFg
        : (_hover ? AppColors.ink : AppColors.textSecondary);
    return Semantics(
      button: true,
      selected: widget.active,
      label: widget.item.label,
      child: FocusableActionDetector(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        },
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            widget.onTap();
            return null;
          }),
        },
        child: PressScale(
            scale: 0.94,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: Container(
                decoration: BoxDecoration(
                    color: (!widget.active && _hover)
                        ? AppColors.pillInactiveBg.withValues(alpha: 0.7)
                        : AppColors.transparent,
                    borderRadius: AppRadius.pillAll,
                    border: _focused
                        ? Border.all(color: AppColors.ink, width: 2)
                        : null),
                alignment: Alignment.center,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (!widget.textOnly)
                    Icon(widget.item.icon, size: 16, color: fg),
                  if (!widget.iconsOnly) ...[
                    if (!widget.textOnly) const SizedBox(width: 7),
                    Text(widget.item.label,
                        style: AppTypography.labelLarge.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: fg)),
                  ],
                  if (widget.item.badge > 0) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                          color:
                              widget.active ? AppColors.onInk : AppColors.ink,
                          borderRadius: AppRadius.pillAll),
                      child: Text('${widget.item.badge}',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: widget.active
                                  ? AppColors.ink
                                  : AppColors.onInk)),
                    ),
                  ],
                ]),
              ),
            )),
      ),
    );
  }
}
