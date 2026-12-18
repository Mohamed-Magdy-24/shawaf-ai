import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../models/models.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/infrastructure_snapshot.dart';
import '../cubit/infrastructure_sites_cubit.dart';

class SitesFacilitiesPage extends StatelessWidget {
  const SitesFacilitiesPage({super.key});

  /// The id-name-state signature of a site list. The page compares it
  /// against the shell's list to notice a site created or edited elsewhere.
  static String _signature(List<Site> sites) => sites
      .map((s) => '${s.id}:${s.name}:${s.code}:${s.isActive}:${s.timezone}')
      .join(',');

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        final infraState = context.watch<InfrastructureSitesCubit>().state;

        InfrastructureSitesSnapshot? snapshot;
        if (infraState is InfrastructureSitesLoaded) snapshot = infraState.snapshot;
        if (infraState is InfrastructureSitesLoading) snapshot = infraState.snapshot;

        // The shell's site list, watched only as a change signal: null
        // while SiteCubit has no settled list to compare against.
        final shellSites = siteState is SiteLoaded ? siteState.sites : null;

        // First visit and a changed shell list each (re)load the
        // snapshot; a load already in flight is left alone, and after a
        // failure the cubit itself refuses to retry inside its cooldown.
        if (shellSites != null &&
            (infraState is InfrastructureSitesInitial ||
                infraState is InfrastructureSitesError ||
                (infraState is! InfrastructureSitesLoading &&
                    snapshot != null &&
                    _signature(snapshot.sites) != _signature(shellSites)))) {
          context.read<InfrastructureSitesCubit>().load();
        }

        final sites = snapshot?.sites ?? const <Site>[];

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: SingleChildScrollView(
            padding: AppSpacing.p24,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: Reveal.stagger([
                Text('Sites',
                    style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
                AppSpacing.vGap4,
                Text(
                  'The sites on this server.',
                  style: AppTypography.bodySmall,
                ),
                AppSpacing.vGap20,
                ...sites.map((s) => Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: AppCard(
                        padding: AppSpacing.p20,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.all(8),
                                      decoration: BoxDecoration(
                                        color: AppColors.elevated,
                                        borderRadius: AppSpacing.roundedXs,
                                        border: Border.all(
                                            color: AppColors.borderline),
                                      ),
                                      child: Icon(AppIcons.production,
                                          color: AppColors.cobalt, size: 20),
                                    ),
                                    AppSpacing.hGap12,
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(s.name.isEmpty ? s.code : s.name,
                                            style: AppTypography.titleMedium),
                                        Text('Code ${s.code}',
                                            style: AppTypography.bodySmall
                                                .copyWith(
                                                    color: AppColors.muted)),
                                      ],
                                    ),
                                  ],
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: AppColors.emerald
                                        .withValues(alpha: 0.15),
                                    borderRadius: AppSpacing.roundedXs,
                                    border:
                                        Border.all(color: AppColors.emerald),
                                  ),
                                  child: Text(
                                      s.isActive
                                          ? 'Active'
                                          : 'Inactive',
                                      style: TextStyle(
                                          color: AppColors.emerald,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          fontFamily: AppTypography.fontFamily)),
                                ),
                              ],
                            ),
                            AppSpacing.vGap16,
                            Divider(color: AppColors.borderline),
                            AppSpacing.vGap12,
                            Text('Timezone ${s.timezone.isEmpty ? 'not reported' : s.timezone}',
                                style: AppTypography.tabularMonoSmall.copyWith(
                                    color: AppColors.dim, fontSize: 11)),
                          ],
                        ),
                      ),
                    )),
              ]),
            ),
          ),
        );
      },
    );
  }
}

