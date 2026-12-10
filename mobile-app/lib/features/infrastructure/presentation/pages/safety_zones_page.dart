import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../cameras/presentation/widgets/zone_rule_form.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/infrastructure_snapshot.dart';
import '../../domain/entities/saved_zone.dart';
import '../../domain/repositories/infrastructure_repository.dart';
import '../cubit/infrastructure_zones_cubit.dart';

/// SavedZone moved to the feature's domain entities with this migration;
/// it is re-exported here so existing imports of the page keep working.
export '../../domain/entities/saved_zone.dart';

/// Every zone saved on the site's cameras, with its name and rules. It has a loading, an
/// empty and an error state, and a bad response can only produce the error state.
class SafetyZonesPage extends StatelessWidget {
  const SafetyZonesPage({super.key});

  Future<void> _edit(BuildContext context, SavedZone z, String site) async {
    var draft = z.rule;
    final saved = await showAppDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text(
                  'Rules for ${z.rule.name.isEmpty ? 'this zone' : z.rule.name}'),
              content: SizedBox(
                  width: 460,
                  child: SingleChildScrollView(
                      child: ZoneRuleForm(
                          initial: z.rule, onChanged: (r) => draft = r))),
              actions: [
                TextButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: () {
                      if (!draft.isValid) {
                        AppToast.show(ctx,
                            'Give the zone a name and at least one active day.',
                            icon: AppIcons.info);
                        return;
                      }
                      Navigator.of(ctx).pop(true);
                    },
                    child: const Text('Save rules')),
              ],
            ));
    if (saved != true || !context.mounted) return;
    try {
      await sl<IInfrastructureRepository>().saveZoneRule(site, z.cameraId, draft);
      if (!context.mounted) return;
      context.read<InfrastructureZonesCubit>().load(site, force: true);
      AppToast.show(context, 'Rules saved for ${draft.name}.');
    } catch (e) {
      if (context.mounted) {
        AppToast.show(context, 'Rules were not saved: $e',
            icon: AppIcons.info);
      }
    }
  }

  static Widget _message(Widget child) =>
      Center(child: Padding(padding: const EdgeInsets.all(24), child: child));

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<SiteCubit, SiteState>(builder: (context, state) {
        if (state is! SiteLoaded) {
          return _message(const Text('Select a site first'));
        }
        final site = state.selectedSite.id;
        final zonesState = context.watch<InfrastructureZonesCubit>().state;

        InfrastructureZonesSnapshot? snapshot;
        if (zonesState is InfrastructureZonesLoaded) snapshot = zonesState.snapshot;
        if (zonesState is InfrastructureZonesLoading) snapshot = zonesState.snapshot;
        final forSite = snapshot != null && snapshot.siteId == site;

        // First visit, a site switch and a settled failure each (re)load
        // the snapshot; a load already in flight is left alone, and after
        // a failure the cubit itself refuses to retry inside its cooldown
        // (Try again and Reload ask with force).
        if (zonesState is InfrastructureZonesInitial ||
            zonesState is InfrastructureZonesError ||
            (zonesState is! InfrastructureZonesLoading && !forSite)) {
          context.read<InfrastructureZonesCubit>().load(site);
        }

        final auth = context.watch<AuthCubit>().state;
        final canEdit = auth is AuthAuthenticated &&
            (auth.role == 'admin' || auth.role == 'operator');
        return Scaffold(
            backgroundColor: AppColors.canvas,
            appBar: AppBar(title: const Text('Saved zones'), actions: [
              IconButton(
                  tooltip: 'Reload saved zones',
                  icon: const Icon(AppIcons.refresh),
                  onPressed: () => context
                      .read<InfrastructureZonesCubit>()
                      .load(site, force: true))
            ]),
            body: _body(context, zonesState, forSite, snapshot, site, canEdit));
      });

  Widget _body(BuildContext context, InfrastructureZonesState zonesState,
      bool forSite, InfrastructureZonesSnapshot? snapshot, String site, bool canEdit) {
    if (zonesState is InfrastructureZonesError && !forSite) {
      return EmptyStateView(
          icon: AppIcons.info,
          title: 'Zones could not be loaded',
          description:
              'The server did not return the saved zones. Nothing was changed.',
          actionLabel: 'Try again',
          onAction: () => context
              .read<InfrastructureZonesCubit>()
              .load(site, force: true));
    }
    if (!forSite) {
      return const Center(child: CircularProgressIndicator());
    }
    final zones = snapshot?.zones ?? const <SavedZone>[];
    if (zones.isEmpty) {
      return const EmptyStateView(
          icon: AppIcons.safetyZonesSquare,
          title: 'No zones saved yet',
          description:
              'Open a camera, press Draw restricted zone, place the corners, name the zone and save it.');
    }
    return ListView(
        padding: const EdgeInsets.all(24),
        children: Reveal.stagger([
          for (final z in zones)
            SoftCard(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Expanded(
                      child: Column(
                          crossAxisAlignment:
                              CrossAxisAlignment.start,
                          children: [
                        Text(
                            z.rule.name.isEmpty
                                ? 'Unnamed zone'
                                : z.rule.name,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium),
                        const SizedBox(height: 4),
                        Text('Camera: ${z.cameraName}'),
                        Text(z.rule.summary),
                        if (z.rule.label.isNotEmpty)
                          Text('Violation says: ${z.rule.label}'),
                      ])),
                  if (canEdit)
                    OutlinedButton(
                        onPressed: () => _edit(context, z, site),
                        child: const Text('Edit rules')),
                ])),
        ]));
  }
}
