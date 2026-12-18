part of 'navigation_shell.dart';

class _RoundButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final void Function(Offset center)? onTapWithOrigin;
  final int badge;

  /// Filled with the ink colour (black in light mode, white in dark mode) with an inverted glyph.
  final bool solid;
  const _RoundButton(
      {super.key,
      required this.icon,
      required this.tooltip,
      this.onTapWithOrigin,
      this.badge = 0,
      this.solid = false});
  @override
  State<_RoundButton> createState() => _RoundButtonState();
}

class _RoundButtonState extends State<_RoundButton> {
  bool _hover = false;
  bool _focused = false;

  void _activate() {
    if (widget.onTapWithOrigin != null) {
      final box = context.findRenderObject() as RenderBox;
      widget.onTapWithOrigin!(box.localToGlobal(box.size.center(Offset.zero)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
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
            _activate();
            return null;
          }),
        },
        child: PressScale(
            child: GestureDetector(
          onTap: () {
            if (widget.onTapWithOrigin != null) {
              final box = context.findRenderObject() as RenderBox;
              widget.onTapWithOrigin!(
                  box.localToGlobal(box.size.center(Offset.zero)));
            }
          },
          child: Stack(clipBehavior: Clip.none, children: [
            AnimatedContainer(
              duration: AppMotion.fast,
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                  color: widget.solid
                      ? (_hover
                          ? AppColors.ink.withValues(alpha: 0.86)
                          : AppColors.ink)
                      : (_hover ? AppColors.pillInactiveBg : AppColors.panel),
                  shape: BoxShape.circle,
                  border: Border.all(
                      width: _focused ? 2 : 1,
                      color: _focused
                          ? (widget.solid ? AppColors.onInk : AppColors.ink)
                          : (widget.solid
                              ? AppColors.ink
                              : AppColors.borderline))),
              child: Icon(widget.icon,
                  size: 18,
                  color: widget.solid ? AppColors.onInk : AppColors.ink),
            ),
            if (widget.badge > 0)
              Positioned(
                right: -3,
                top: -3,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  constraints: const BoxConstraints(minWidth: 17),
                  // Reference: the badge is the inverse of the button it sits on, never a colour.
                  decoration: BoxDecoration(
                      color: widget.solid ? AppColors.onInk : AppColors.ink,
                      borderRadius: AppRadius.pillAll,
                      border: Border.all(color: AppColors.canvas, width: 2)),
                  child: Text(widget.badge > 99 ? '99+' : '${widget.badge}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color:
                              widget.solid ? AppColors.ink : AppColors.onInk)),
                ),
              ),
          ]),
        )),
      ),
    );
  }
}

/// Keyboard access for a popup trigger: one Tab stop, a 2px ink ring while focused,
/// and Enter/Space opens the menu. Pointer taps still go to the popup button itself.
class _FocusOutline extends StatefulWidget {
  final Widget child;

  /// When set, Enter/Space calls this instead of opening a popup menu.
  final VoidCallback? onActivate;
  const _FocusOutline({required this.child, this.onActivate});
  @override
  State<_FocusOutline> createState() => _FocusOutlineState();
}

class _FocusOutlineState extends State<_FocusOutline> {
  bool _focused = false;

  void _openMenu() {
    void visit(Element e) {
      if (e is StatefulElement && e.state is PopupMenuButtonState) {
        // ignore: avoid_dynamic_calls
        (e.state as dynamic).showButtonMenu();
        return;
      }
      e.visitChildElements(visit);
    }

    (context as Element).visitChildElements(visit);
  }

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
      },
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
          if (widget.onActivate != null) {
            widget.onActivate!();
          } else {
            _openMenu();
          }
          return null;
        }),
      },
      // The ring sits outside the trigger (2px gap) so it stays visible on the black filled buttons.
      child: DecoratedBox(
        decoration: BoxDecoration(
            borderRadius: AppRadius.pillAll,
            border: Border.all(
                color: _focused ? AppColors.ink : AppColors.transparent,
                width: 2)),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: ExcludeFocus(child: widget.child),
        ),
      ),
    );
  }
}
