import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../theme/app_theme.dart';
import '../ui/soft_card.dart';

/// A capability boundary, never a simulated success or fabricated telemetry.
class UnavailablePage extends StatelessWidget {
  final String title;
  final String reason;
  const UnavailablePage({super.key, required this.title, required this.reason});

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
        children: [
          Text(title, style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
          const SizedBox(height: 16),
          SoftCard(
            padding: const EdgeInsets.all(24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(AppIcons.info, size: 32, color: AppColors.textMuted),
              const SizedBox(height: 14),
              Text('Not available in this version', style: AppTypography.titleLarge),
              const SizedBox(height: 8),
              Text(reason, style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: 20),
              Wrap(spacing: 12, runSpacing: 12, children: [
                OutlinedButton(onPressed: () => context.go('/overview'), child: const Text('Dashboard')),
                OutlinedButton(onPressed: () => context.go('/inbox'), child: const Text('Real incident records')),
              ]),
            ]),
          ),
        ],
      );
}
