import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// Binds Cmd+K and Ctrl+K to [onSearch] anywhere in the app shell.
class ShortcutListener extends StatelessWidget {
  final Widget child;
  final VoidCallback onSearch;
  const ShortcutListener({super.key, required this.child, required this.onSearch});

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): onSearch,
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): onSearch,
      },
      child: Focus(autofocus: true, child: child),
    );
  }
}
