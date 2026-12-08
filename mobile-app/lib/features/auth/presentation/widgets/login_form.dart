import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/password_field.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_button.dart';

class LoginForm extends StatelessWidget {
  final TextEditingController usernameController;
  final TextEditingController passwordController;
  final bool isLoading;
  final String? errorMessage;
  final VoidCallback onSubmit;
  final bool remember;
  final ValueChanged<bool>? onRememberChanged;

  const LoginForm({
    super.key,
    required this.usernameController,
    required this.passwordController,
    required this.isLoading,
    this.errorMessage,
    required this.onSubmit,
    this.remember = false,
    this.onRememberChanged,
  });

  @override
  Widget build(BuildContext context) {
    // One autofill group = one real form for the browser, so Chrome offers to save and fill the sign-in.
    return AutofillGroup(
        child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (errorMessage != null && errorMessage!.isNotEmpty) ...[
          Container(
            padding: AppSpacing.p12,
            decoration: BoxDecoration(
              color: AppColors.sev1RedGlow,
              borderRadius: AppSpacing.roundedSm,
              border: Border.all(color: AppColors.sev1Red, width: 1.0),
            ),
            child: Row(
              children: [
                Icon(AppIcons.error,
                    color: AppColors.sev1Red, size: 18),
                AppSpacing.hGap8,
                Expanded(
                  child: Text(
                    errorMessage!,
                    style: AppTypography.bodySmall
                        .copyWith(color: AppColors.sev1Red),
                  ),
                ),
              ],
            ),
          ),
          AppSpacing.vGap16,
        ],
        TextField(
          controller: usernameController,
          enabled: !isLoading,
          autofillHints: const [AutofillHints.username],
          keyboardType: TextInputType.text,
          textInputAction: TextInputAction.next,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Username',
            prefixIcon:
                Icon(AppIcons.person, color: AppColors.textSecondary),
          ),
        ),
        AppSpacing.vGap16,
        PasswordField(
          controller: passwordController,
          enabled: !isLoading,
          onSubmitted: (_) => onSubmit(),
          autofillHints: const [AutofillHints.password],
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: 'Password',
            prefixIcon:
                Icon(AppIcons.lock, color: AppColors.textSecondary),
          ),
        ),
        AppSpacing.vGap8,
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Checkbox(
              key: const Key('remember-me'),
              value: remember,
              onChanged: isLoading || onRememberChanged == null ? null : (v) => onRememberChanged!(v ?? false)),
          Expanded(
              child: Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Remember me on this device', style: AppTypography.bodySmall),
                    Text('Keeps your username and signs you in next time. Your password is never saved. Signing out clears it.',
                        style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted, fontSize: 11)),
                  ]))),
        ]),
        AppSpacing.vGap16,
        AppButton(
          label: 'Sign in',
          icon: AppIcons.login,
          isLoading: isLoading,
          onPressed: onSubmit,
        ),
      ],
    ));
  }
}
