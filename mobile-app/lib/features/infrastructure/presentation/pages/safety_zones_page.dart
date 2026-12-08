import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../cameras/domain/zone_rule.dart';
import '../../../cameras/presentation/widgets/zone_rule_form.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';

/// One saved zone as the backend reports it.
class SavedZone {
  final String id, cameraId, cameraName;
  final ZoneRule rule;
  const SavedZone(
      {required this.id,
      required this.cameraId,
      required this.cameraName,
      required this.rule});

  /// Returns null for an entry that is not a usable zone, so one bad row never breaks the page.
  static SavedZone? tryParse(dynamic j) {
    if (j is! Map || j['camera_id'] is! String) return null;
    final cameraId = j['camera_id'] as String;
    final name = j['name'] is String ? j['name'] as String : '';
    final rule = ZoneRule.fromJson(j['rule']);
    return SavedZone(
      id: '${j['id'] ?? cameraId}',
      cameraId: cameraId,
      cameraName:
          j['camera_name'] is String && (j['camera_name'] as String).isNotEmpty
              ? j['camera_name'] as String
              : cameraId,
      rule: rule.name.isEmpty ? rule.copyWith(name: name) : rule,
    );
  }
}

/// Every zone saved on the site's cameras, with its name and rules. It has a loading, an
/// empty and an error state, and a bad response can only produce the error state.
class SafetyZonesPage extends StatefulWidget {
  const SafetyZonesPage({super.key});
  @override
  State<SafetyZonesPage> createState() => _SafetyZonesPageState();
}

class _SafetyZonesPageState extends State<SafetyZonesPage> {
  String? _site;
  Future<List<SavedZone>>? _zones;

  Future<List<SavedZone>> _fetch(String site) async {
    final res = await sl<IApiClient>()
        .get('/api/v1/zones', queryParams: {'site_id': site});
    // The client returns the unwrapped list for collection endpoints; accept the wrapped form too.
    final list = res is List ? res : (res is Map ? (res['data'] ?? res['zones']) : null);
    if (list is! List) throw const FormatException('Unexpected zones response');
    return [
      for (final j in list)
        if (SavedZone.tryParse(j) case final z?) z
    ];
  }

  void _load(String site) {
    _site = site;
    _zones = _fetch(site);
  }

  Future<void> _edit(SavedZone z, String site) async {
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
    if (saved != true || !mounted) return;
    try {
      await sl<IApiClient>().put(
          '/api/v1/sites/$site/cameras/${z.cameraId}/zone',
          body: draft.toJson());
      if (!mounted) return;
      setState(() => _load(site));
      AppToast.show(context, 'Rules saved for ${draft.name}.');
    } catch (e) {
      if (mounted)
        AppToast.show(context, 'Rules were not saved: $e',
            icon: AppIcons.info);
    }
  }

  Widget _message(Widget child) =>
      Center(child: Padding(padding: const EdgeInsets.all(24), child: child));

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<SiteCubit, SiteState>(builder: (context, state) {
        if (state is! SiteLoaded)
          return _message(const Text('Select a site first'));
        final site = state.selectedSite.id;
        if (_site != site) _load(site);
        final auth = context.watch<AuthCubit>().state;
        final canEdit = auth is AuthAuthenticated &&
            (auth.role == 'admin' || auth.role == 'operator');
        return Scaffold(
            backgroundColor: AppColors.canvas,
            appBar: AppBar(title: const Text('Saved zones'), actions: [
              IconButton(
                  tooltip: 'Reload saved zones',
                  icon: const Icon(AppIcons.refresh),
                  onPressed: () => setState(() => _load(site)))
            ]),
            body: FutureBuilder<List<SavedZone>>(
                future: _zones,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done)
                    return const Center(child: CircularProgressIndicator());
                  if (snap.hasError) {
                    return EmptyStateView(
                        icon: AppIcons.info,
                        title: 'Zones could not be loaded',
                        description:
                            'The server did not return the saved zones. Nothing was changed.',
                        actionLabel: 'Try again',
                        onAction: () => setState(() => _load(site)));
                  }
                  final zones = snap.data ?? const <SavedZone>[];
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
                                      onPressed: () => _edit(z, site),
                                      child: const Text('Edit rules')),
                              ])),
                      ]));
                }));
      });
}
