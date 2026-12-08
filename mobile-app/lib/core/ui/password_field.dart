import 'package:material_ui/material_ui.dart';
import '../theme/app_icons.dart';

import '../theme/app_colors.dart';

/// A text field for secrets. Hidden by default; the eye button shows or hides what was typed.
/// Same look as the other fields, the eye is only added as the trailing icon.
class PasswordField extends StatefulWidget {
  const PasswordField({
    super.key,
    required this.controller,
    required this.decoration,
    this.enabled = true,
    this.onSubmitted,
    this.style,
    this.enableSuggestions = false,
    this.autofillHints,
    this.textInputAction,
  });

  final TextEditingController controller;
  final InputDecoration decoration;
  final bool enabled;
  final ValueChanged<String>? onSubmitted;
  final TextStyle? style;
  final bool enableSuggestions;

  /// Tells the browser or phone what this field is (AutofillHints.password) so its password manager can save and fill it.
  final Iterable<String>? autofillHints;
  final TextInputAction? textInputAction;

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      obscureText: !_visible,
      enabled: widget.enabled,
      onSubmitted: widget.onSubmitted,
      style: widget.style,
      enableSuggestions: widget.enableSuggestions,
      autocorrect: false,
      autofillHints: widget.autofillHints,
      textInputAction: widget.textInputAction,
      decoration: widget.decoration.copyWith(
        suffixIcon: IconButton(
          key: const Key('password-visibility'),
          tooltip: _visible ? 'Hide password' : 'Show password',
          icon: Icon(
            _visible ? AppIcons.visibilityOff : AppIcons.visibility,
            size: 20,
            color: AppColors.textSecondary,
          ),
          onPressed: () => setState(() => _visible = !_visible),
        ),
      ),
    );
  }
}
