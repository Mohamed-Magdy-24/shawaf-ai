import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../cubit/site_cubit.dart';

/// One place that explains why no site can be shown. Replaces four copies of the same
/// error block. When no site exists yet, the IT admin gets a form to create the first one.
class SiteErrorView extends StatelessWidget {
  final SiteError state;

  const SiteErrorView({super.key, required this.state});

  bool get _isAuthError {
    final message = state.message.toLowerCase();
    return message.contains('unauthorized') ||
        message.contains('401') ||
        message.contains('session expired');
  }

  @override
  Widget build(BuildContext context) {
    if (state is SiteEmptyError) {
      final auth = context.watch<AuthCubit>().state;
      if (auth is AuthAuthenticated && auth.role == 'admin') {
        return const CreateSiteForm();
      }
      return ErrorStateView(
        errorMessage:
            'No site exists yet. Ask your IT admin to create the first site.',
        actionLabel: 'Refresh',
        onRetry: () => context.read<SiteCubit>().loadSites(),
      );
    }
    return ErrorStateView(
      errorMessage: state.message,
      actionLabel: _isAuthError ? 'Sign in' : 'Try again',
      onRetry: () {
        if (_isAuthError) {
          context.go('/login');
        } else {
          context.read<SiteCubit>().loadSites();
        }
      },
    );
  }
}

/// Creates a site from typed values only. No name, code or timezone is pre-filled.
class CreateSiteForm extends StatefulWidget {
  /// Title shown above the form. Defaults to the first-site wording.
  final String title;

  /// Called after the site was created (used to close the dialog).
  final VoidCallback? onCreated;

  const CreateSiteForm(
      {super.key, this.title = 'Create your first site', this.onCreated});

  @override
  State<CreateSiteForm> createState() => _CreateSiteFormState();
}

class _CreateSiteFormState extends State<CreateSiteForm> {
  final _name = TextEditingController();
  final _code = TextEditingController();
  final _timezone = TextEditingController();
  final _location = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    _timezone.dispose();
    _location.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_name.text.trim().isEmpty ||
        _code.text.trim().isEmpty ||
        _timezone.text.trim().isEmpty) {
      setState(() => _error = 'Name, code and timezone are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final cubit = context.read<SiteCubit>();
    final problem = await cubit.createSite(
      name: _name.text.trim(),
      code: _code.text.trim(),
      timezone: _timezone.text.trim(),
      location: _location.text.trim(),
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _saving = false;
      _error = problem;
    });
    if (problem == null) widget.onCreated?.call();
  }

  Widget _field(TextEditingController controller, String label, {String? hint}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: TextField(
        controller: controller,
        enabled: !_saving,
        decoration: InputDecoration(labelText: label, hintText: hint),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: AppSpacing.p24,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.title, style: AppTypography.titleLarge),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'A site is one factory or building. Cameras, people and alerts belong to a site.',
                style: AppTypography.bodyMedium
                    .copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.lg),
              _field(_name, 'Site name'),
              _field(_code, 'Short code', hint: 'Letters and digits, up to 20'),
              _field(_timezone, 'Timezone', hint: 'IANA name, for example Africa/Cairo'),
              _field(_location, 'Location (optional)'),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.md),
                  child: Text(_error!,
                      style: AppTypography.bodyMedium
                          .copyWith(color: AppColors.sev1RedDark)),
                ),
              AppButton(
                label: 'Create site',
                isLoading: _saving,
                onPressed: _saving ? null : _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
