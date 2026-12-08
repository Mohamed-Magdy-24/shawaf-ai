import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../models/models.dart';

class EmployeeDetailPage extends StatelessWidget {
  final Employee? employee;

  const EmployeeDetailPage({super.key, this.employee});

  @override
  Widget build(BuildContext context) {
    final emp = employee;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        title: Text(emp != null ? emp.fullName : 'Employee'),
        leading: IconButton(
          icon: const Icon(AppIcons.back),
          onPressed: () => context.go('/employees'),
        ),
      ),
      body: SingleChildScrollView(
        padding: AppSpacing.p24,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: AppCard(
              padding: AppSpacing.p24,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: Reveal.stagger([
                  Row(
                    children: [
                      Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          color: AppColors.elevated,
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.borderline),
                        ),
                        child: Icon(AppIcons.personFilled,
                            size: 36, color: AppColors.cobalt),
                      ),
                      AppSpacing.hGap16,
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(emp?.fullName ?? 'Unknown Worker',
                                style: AppTypography.titleLarge),
                            AppSpacing.vGap4,
                            Text(
                                'ID: ${emp?.employeeId ?? "—"} · Department: ${emp?.department ?? "—"}',
                                style: AppTypography.tabularMonoSmall
                                    .copyWith(color: AppColors.muted)),
                          ],
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.vGap24,
                  Divider(color: AppColors.borderline),
                  AppSpacing.vGap16,
                  _buildDetailRow('Site ID', emp?.siteId ?? '—'),
                  _buildDetailRow(
                      'Enrollment Source', emp?.sourceType ?? 'MANUAL_UPLOAD'),
                  _buildDetailRow('Status',
                      emp?.isActive == true ? 'Enrolled' : 'Inactive'),
                  _buildDetailRow('Face Matching',
                      'Not built yet. Only the profile photo is stored.'),
                  AppSpacing.vGap24,
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      AppButton(
                        label: 'Back to team',
                        variant: ButtonVariant.outlined,
                        onPressed: () => context.go('/employees'),
                      ),
                    ],
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
          AppSpacing.hGap12,
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style:
                  AppTypography.tabularMonoSmall.copyWith(color: AppColors.ink),
            ),
          ),
        ],
      ),
    );
  }
}
