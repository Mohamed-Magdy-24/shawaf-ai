import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/widgets/empty_state_view.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/employee_cubit.dart';
import '../../domain/import_rows.dart';

class EmployeeImportPage extends StatefulWidget {
  const EmployeeImportPage({super.key});

  @override
  State<EmployeeImportPage> createState() => _EmployeeImportPageState();
}

class _EmployeeImportPageState extends State<EmployeeImportPage> {
  int _currentStep = 1;
  final TextEditingController _dataController = TextEditingController();
  bool _isProcessing = false;
  int _validCount = 0;
  String? _statusMessage;
  ImportPlan? _plan;

  List<String> _knownDepartments() {
    final st = context.read<EmployeeCubit>().state;
    return st is EmployeeLoaded ? {for (final e in st.employees) e.department}.toList() : const [];
  }

  void _processPreview() {
    final text = _dataController.text.trim();
    if (text.isEmpty) {
      setState(() => _statusMessage =
          'Please enter or paste CSV/spreadsheet rows to preview.');
      return;
    }

    final plan = parseImportRows(text, known: _knownDepartments());
    if (plan.rows.isEmpty) {
      setState(() => _statusMessage = 'No usable rows. Each row needs an employee id and a name.');
      return;
    }
    setState(() {
      _validCount = plan.rows.length;
      _plan = plan;
      _currentStep = 2;
      _statusMessage = null;
    });
  }

  void _commitImport(String siteId) async {
    setState(() => _isProcessing = true);
    try {
      final count = await context
          .read<EmployeeCubit>()
          .bulkImport(siteId, (_plan ?? parseImportRows(_dataController.text, known: _knownDepartments())).toCsv());
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _currentStep = 3;
          _validCount = count;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isProcessing = false;
          _statusMessage = 'Import failed. Check the CSV columns and connection.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        final site = siteState is SiteLoaded ? siteState.selectedSite : null;
        final siteCode = site?.code ?? '—';
        final siteId = site?.id ?? '';
        if (site == null) {
          return Scaffold(
            backgroundColor: AppColors.canvas,
            appBar: AppBar(
              title: const Text('Import employees'),
              leading: IconButton(icon: const Icon(AppIcons.back), onPressed: () => context.go('/employees')),
            ),
            body: EmptyStateView(
              icon: AppIcons.addSite,
              title: 'Create a site first',
              description: 'Employees belong to a site. Create your site on the Overview page, then import them here.',
              actionLabel: 'Go to Overview',
              onAction: () => context.go('/overview'),
            ),
          );
        }

        return Scaffold(
          backgroundColor: AppColors.canvas,
          appBar: AppBar(
            title: Text('Import employees · $siteCode'),
            leading: IconButton(
              icon: const Icon(AppIcons.back),
              onPressed: () => context.go('/employees'),
            ),
          ),
          body: SingleChildScrollView(
            padding: AppSpacing.p24,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: AppCard(
                  padding: AppSpacing.p24,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: Reveal.stagger([
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _buildStepIndicator(
                              1, 'Upload / Paste', _currentStep >= 1),
                          Expanded(
                              child: Divider(
                                  color: AppColors.borderline,
                                  indent: 8,
                                  endIndent: 8)),
                          _buildStepIndicator(
                              2, 'Input Preview', _currentStep >= 2),
                          Expanded(
                              child: Divider(
                                  color: AppColors.borderline,
                                  indent: 8,
                                  endIndent: 8)),
                          _buildStepIndicator(
                              3, 'Commit Results', _currentStep >= 3),
                        ],
                      ),
                      AppSpacing.vGap24,
                      if (_statusMessage != null) ...[
                        Container(
                          padding: AppSpacing.p12,
                          decoration: BoxDecoration(
                            color: AppColors.crimson.withValues(alpha: 0.15),
                            borderRadius: AppSpacing.roundedSm,
                            border: Border.all(color: AppColors.crimson),
                          ),
                          child: Text(_statusMessage!,
                              style: AppTypography.bodySmall
                                  .copyWith(color: AppColors.crimson)),
                        ),
                        AppSpacing.vGap16,
                      ],
                      if (_currentStep == 1) ...[
                        Text('Paste CSV or spreadsheet rows',
                            style: AppTypography.titleSmall),
                        AppSpacing.vGap8,
                        Text(
                          'Format: employee_id, full_name, department\nExample: EMP-101, Ahmed Ali, Operations',
                          style: AppTypography.tabularMonoSmall
                              .copyWith(fontSize: 11, color: AppColors.muted),
                        ),
                        AppSpacing.vGap16,
                        TextField(
                          controller: _dataController,
                          maxLines: 8,
                          style: AppTypography.tabularMonoSmall
                              .copyWith(fontSize: 12),
                          decoration: const InputDecoration(
                            hintText:
                                'EMP-101, Ahmed Ali, Operations\nEMP-102, Tarek Omar, Safety',
                          ),
                        ),
                        AppSpacing.vGap24,
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            AppButton(
                              label: 'Preview rows',
                              variant: ButtonVariant.primary,
                              onPressed: _processPreview,
                            ),
                          ],
                        ),
                      ] else if (_currentStep == 2) ...[
                        Text('Review rows before import',
                            style: AppTypography.titleSmall),
                        AppSpacing.vGap16,
                        Container(
                          padding: AppSpacing.p16,
                          decoration: BoxDecoration(
                            color: AppColors.canvas,
                            borderRadius: AppSpacing.roundedSm,
                            border: Border.all(color: AppColors.borderline),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Rows ready: $_validCount${_plan == null || _plan!.skipped == 0 ? '' : ' (${_plan!.skipped} skipped)'}',
                                  style: AppTypography.tabularMonoSmall
                                      .copyWith(fontWeight: FontWeight.bold)),
                              if (_plan != null) ...[
                                AppSpacing.vGap8,
                                Text(_plan!.perDepartment.entries.map((e) => '${e.key}: ${e.value}').join('   '),
                                    key: const Key('import-page-departments'), style: AppTypography.tabularMonoSmall.copyWith(fontSize: 12)),
                                if (_plan!.newDepartments(_knownDepartments()).isNotEmpty) ...[
                                  AppSpacing.vGap8,
                                  Text('New departments to add: ${_plan!.newDepartments(_knownDepartments()).join(', ')}', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 12)),
                                ],
                              ],
                              AppSpacing.vGap8,
                              Text(
                                  'Employees already in the system with the same ID are left unchanged.',
                                  style: AppTypography.tabularMonoSmall
                                      .copyWith(
                                          color: AppColors.muted,
                                          fontSize: 11)),
                              AppSpacing.vGap8,
                              Text(
                                  'No database validation has run yet. The server validates on import.',
                                  style: TextStyle(
                                      color: AppColors.emerald,
                                      fontSize: 11,
                                      fontFamily: AppTypography.fontFamily)),
                            ],
                          ),
                        ),
                        AppSpacing.vGap24,
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            AppButton(
                              label: 'Back',
                              variant: ButtonVariant.outlined,
                              onPressed: () => setState(() => _currentStep = 1),
                            ),
                            AppButton(
                              label: 'Confirm import',
                              variant: ButtonVariant.primary,
                              isLoading: _isProcessing,
                              onPressed: () => _commitImport(siteId),
                            ),
                          ],
                        ),
                      ] else ...[
                        Text('Import complete',
                            style: AppTypography.titleSmall),
                        AppSpacing.vGap16,
                        Container(
                          padding: AppSpacing.p16,
                          decoration: BoxDecoration(
                            color: AppColors.emerald.withValues(alpha: 0.1),
                            borderRadius: AppSpacing.roundedSm,
                            border: Border.all(color: AppColors.emerald),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(AppIcons.success,
                                      color: AppColors.emerald, size: 20),
                                  AppSpacing.hGap8,
                                  Text(
                                      _validCount == 0
                                          ? 'No new employees were added to $siteCode.'
                                          : 'Added $_validCount new ${_validCount == 1 ? 'employee' : 'employees'} to $siteCode.',
                                      style: AppTypography.titleSmall
                                          .copyWith(color: AppColors.emerald)),
                                ],
                              ),
                              AppSpacing.vGap8,
                              Text(
                                  _validCount == 0
                                      ? 'Every ID was already in the system, so nothing changed.'
                                      : 'They are saved and now appear in the team list.',
                                  style: AppTypography.bodySmall),
                            ],
                          ),
                        ),
                        AppSpacing.vGap24,
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            AppButton(
                              label: 'Back to team',
                              variant: ButtonVariant.primary,
                              onPressed: () => context.go('/employees'),
                            ),
                          ],
                        ),
                      ],
                    ]),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStepIndicator(int stepNum, String title, bool isActive) {
    return Row(
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: isActive ? AppColors.cobalt : AppColors.elevated,
            shape: BoxShape.circle,
            border: Border.all(
                color: isActive ? AppColors.cobalt : AppColors.borderline),
          ),
          child: Center(
            child: Text(
              '$stepNum',
              style: TextStyle(
                color: isActive ? AppColors.ink : AppColors.muted,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
        AppSpacing.hGap8,
        Text(
          title,
          style: AppTypography.bodySmall.copyWith(
            color: isActive ? AppColors.ink : AppColors.muted,
            fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ],
    );
  }
}
