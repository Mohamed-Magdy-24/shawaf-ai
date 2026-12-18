import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../models/models.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../../core/widgets/refresh_icon_button.dart';
import '../cubit/employee_cubit.dart';
import '../widgets/presence_radar_widget.dart';

class EmployeePresencePage extends StatelessWidget {
  const EmployeePresencePage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        final siteCode =
            siteState is SiteLoaded ? siteState.selectedSite.code : '—';
        final siteId = siteState is SiteLoaded ? siteState.selectedSite.id : '';

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: SingleChildScrollView(
            padding: AppSpacing.p24,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: Reveal.stagger([
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text('Presence',
                                style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
                            AppSpacing.hGap8,
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.elevated,
                                borderRadius: AppSpacing.roundedXs,
                                border: Border.all(color: AppColors.borderline),
                              ),
                              child: Text(
                                siteCode,
                                style: AppTypography.tabularMonoSmall.copyWith(
                                  color: AppColors.ink,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        AppSpacing.vGap4,
                        Text(
                          'Stored presence records. A name appears only when an admin has turned on Face matching, and every match is a lead for a person to confirm, not a final identification.',
                          style: AppTypography.bodySmall,
                        ),
                      ],
                    )),
                    RefreshIconButton(
                      size: 20,
                      color: AppColors.muted,
                      onRefresh: () async {
                        if (siteId.isNotEmpty) {
                          await context.read<EmployeeCubit>().load(siteId);
                        }
                      },
                    ),
                  ],
                ),
                AppSpacing.vGap20,
                BlocBuilder<EmployeeCubit, EmployeeState>(
                  builder: (context, empState) {
                    if (empState is EmployeeLoading) {
                      return Center(
                          child: CircularProgressIndicator(
                              color: AppColors.cobalt));
                    }
                    if (empState is EmployeeError) {
                      return ErrorStateView(
                        errorMessage: empState.message,
                        onRetry: () =>
                            context.read<EmployeeCubit>().load(siteId),
                      );
                    }

                    final presence = empState is EmployeeLoaded
                        ? empState.presence
                        : <EmployeePresence>[];
                    if (presence.isEmpty) {
                      return AppCard(
                        padding: AppSpacing.p24,
                        child: Column(
                          children: [
                            Icon(AppIcons.radar,
                                size: 48, color: AppColors.dim),
                            AppSpacing.vGap12,
                            Text('No one matched yet',
                                style: AppTypography.titleMedium),
                            AppSpacing.vGap8,
                            Text(
                              'Nobody has been matched yet. Face matching is off by default; an admin turns it on in Settings, Identity.',
                              style: AppTypography.bodySmall
                                  .copyWith(color: AppColors.muted),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      );
                    }

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PresenceRadarWidget(presenceList: presence),
                        AppSpacing.vGap16,
                        LayoutBuilder(
                          builder: (context, box) {
                            // The TimelineBoard treatment, as in the
                            // violations inbox: below the table's minimum
                            // width the table keeps that width and scrolls
                            // horizontally instead of squeezing its columns.
                            final table = AppCard(
                              padding: EdgeInsets.zero,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 12),
                                    decoration: BoxDecoration(
                                      color: AppColors.canvas,
                                      borderRadius: const BorderRadius.vertical(
                                          top: Radius.circular(8)),
                                      border: Border(
                                          bottom: BorderSide(
                                              color: AppColors.borderline)),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                            flex: 2,
                                            child: Text('Employee ID',
                                                style: _headerStyle)),
                                        Expanded(
                                            flex: 3,
                                            child:
                                                Text('NAME', style: _headerStyle)),
                                        Expanded(
                                            flex: 3,
                                            child: Text('Camera and zone',
                                                style: _headerStyle)),
                                        Expanded(
                                            flex: 2,
                                            child: Text('Confidence',
                                                style: _headerStyle)),
                                      ],
                                    ),
                                  ),
                                  ListView.separated(
                                    shrinkWrap: true,
                                    physics: const NeverScrollableScrollPhysics(),
                                    itemCount: presence.length,
                                    separatorBuilder: (_, __) => Divider(
                                        height: 1, color: AppColors.borderline),
                                    itemBuilder: (context, index) {
                                      final p = presence[index];
                                      return Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 16, vertical: 12),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              flex: 2,
                                              child: Text(p.employeeId,
                                                  style: AppTypography
                                                      .tabularMonoSmall
                                                      .copyWith(
                                                          fontWeight:
                                                              FontWeight.bold)),
                                            ),
                                            Expanded(
                                                flex: 3,
                                                child: Text(p.fullName,
                                                    style:
                                                        AppTypography.bodySmall)),
                                            Expanded(
                                              flex: 3,
                                              child: Text(
                                                  '${p.cameraId} · ${p.zoneId ?? "General"}',
                                                  style: AppTypography
                                                      .tabularMonoSmall
                                                      .copyWith(
                                                          color: AppColors.muted)),
                                            ),
                                            Expanded(
                                              flex: 2,
                                              child: Text(
                                                  '${(p.confidence * 100).toStringAsFixed(1)}%',
                                                  style: AppTypography
                                                      .tabularMonoSmall
                                                      .copyWith(
                                                          color:
                                                              AppColors.emerald)),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            );
                            if (box.maxWidth >= AppSpacing.tableMinWidth) return table;
                            return SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: SizedBox(width: AppSpacing.tableMinWidth, child: table),
                            );
                          },
                        ),
                      ],
                    );
                  },
                ),
              ]),
            ),
          ),
        );
      },
    );
  }

  static TextStyle get _headerStyle => TextStyle(
        color: AppColors.muted,
        fontSize: 10,
        fontWeight: FontWeight.w600,
        fontFamily: AppTypography.fontFamily,
        letterSpacing: 0.8,
      );
}
