import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show TextInput;
import 'package:material_ui/material_ui.dart';
import '../widgets/server_address_button.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../cubit/auth_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../widgets/login_form.dart';
import '../../../../core/storage/remembered_login.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final TextEditingController usernameController = TextEditingController();
  final TextEditingController passwordController = TextEditingController();
  bool remember = false;

  @override
  void initState() {
    super.initState();
    RememberedLogin.isOn().then((on) async {
      final u = on ? await RememberedLogin.username() : '';
      if (mounted && on) setState(() { remember = true; if (usernameController.text.isEmpty) usernameController.text = u; });
    });
  }

  @override
  void dispose() {
    usernameController.dispose();
    passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Center(
        child: SingleChildScrollView(
          padding: AppSpacing.p24,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: BlocConsumer<AuthCubit, AuthState>(
              listener: (context, state) {
                if (state is AuthAuthenticated) {
                  // Tell the browser the sign-in worked: this is what makes Chrome offer to save the password.
                  TextInput.finishAutofillContext(shouldSave: true);
                  context.read<SiteCubit>().loadSites();
                  context.go('/overview');
                }
              },
              builder: (context, state) {
                final isLoading = state is AuthLoading;
                final errorMessage =
                    state is AuthUnauthenticated ? state.errorMessage : null;

                return AppCard(
                  padding: AppSpacing.p32,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: Reveal.stagger([
                      Text(
                        'SHAWAF AI',
                        style: AppTypography.headlineMedium,
                      ),
                      AppSpacing.vGap4,
                      Text(
                        'Industrial Safety Operator Console',
                        style: AppTypography.bodySmall
                            .copyWith(color: AppColors.textSecondary),
                      ),
                      AppSpacing.vGap32,
                      LoginForm(
                        usernameController: usernameController,
                        passwordController: passwordController,
                        isLoading: isLoading,
                        errorMessage: errorMessage,
                        remember: remember,
                        onRememberChanged: (v) => setState(() => remember = v),
                        onSubmit: () {
                          context.read<AuthCubit>().login(
                                usernameController.text,
                                passwordController.text,
                                remember: remember,
                              );
                        },
                      ),
                      if (!kIsWeb) ...[
                        AppSpacing.vGap16,
                        const ServerAddressButton()
                      ],
                    ]),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
