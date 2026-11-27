import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';

/// Admin switches for face matching and cross-camera linking. Both are off until an
/// administrator turns them on; the state shown here is read from the server.
class IdentitySettingsCard extends StatefulWidget {
  const IdentitySettingsCard({super.key});
  @override
  State<IdentitySettingsCard> createState() => _IdentitySettingsCardState();
}

class _IdentitySettingsCardState extends State<IdentitySettingsCard> {
  Map<String, dynamic>? st;
  String? error;
  bool busy = false;
  String? siteId;
  IApiClient get api => sl<IApiClient>();

  String get _path => '/api/v1/sites/$siteId/identity-settings';

  Future<void> _load() async {
    try {
      final r = await api.get(_path);
      if (mounted) setState(() => st = Map<String, dynamic>.from(r as Map));
    } catch (e) {
      if (mounted) setState(() => error = 'Could not load identity settings.');
    }
  }

  Future<void> _set({bool? face, bool? cross}) async {
    final cur = st!;
    setState(() { busy = true; error = null; });
    try {
      final r = await api.put(_path, body: {
        'face_matching': face ?? cur['face_matching'] == true,
        'cross_camera_linking': cross ?? cur['cross_camera_linking'] == true,
      });
      if (mounted) setState(() => st = Map<String, dynamic>.from(r as Map));
    } catch (e) {
      if (mounted) setState(() => error = 'Could not save. Only an administrator can change this.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final site = context.watch<SiteCubit>().state;
    if (site is! SiteLoaded) return const SizedBox.shrink();
    if (siteId != site.selectedSite.id) {
      siteId = site.selectedSite.id;
      st = null;
      _load();
    }
    final s = st;
    final theme = Theme.of(context);
    final ready = s?['worker_ready'] == true;
    final faceOn = s?['face_matching'] == true;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 16),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Identity', style: theme.textTheme.titleLarge),
          const SizedBox(height: 6),
          const Text('Both switches are off until you turn them on. While face matching is off, no face is read and '
              'no enrolled photo data is loaded; violations and incidents work anonymously as "person".'),
          const SizedBox(height: 8),
          if (s == null && error == null) const LinearProgressIndicator(),
          if (error != null) Text(error!, style: TextStyle(color: theme.colorScheme.error)),
          if (s != null) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Face matching'),
              subtitle: const Text('Compare faces seen on camera with enrolled employees. A match is a lead for a '
                  'person to confirm, not a final identification. Low confidence stays "person".'),
              value: faceOn,
              onChanged: busy ? null : (v) => _set(face: v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Cross-camera linking'),
              subtitle: const Text('Follow one person across cameras into a single incident clip. Works without '
                  'face matching.'),
              value: s['cross_camera_linking'] == true,
              onChanged: busy ? null : (v) => _set(cross: v),
            ),
            if (faceOn && !ready)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Face matching is on but the face models are not available on the worker'
                    '${(s['worker_detail'] ?? '').toString().isEmpty ? '.' : ': ${s['worker_detail']}'} '
                    'People will stay "person" until they are installed.',
                    style: TextStyle(color: theme.colorScheme.error)),
              ),
            if ((s['updated_by'] ?? '').toString().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Last changed by ${(s['updated_by_name'] ?? '').toString().isNotEmpty ? s['updated_by_name'] : s['updated_by']}', style: theme.textTheme.bodySmall),
              ),
          ],
        ]),
      ),
    );
  }
}
