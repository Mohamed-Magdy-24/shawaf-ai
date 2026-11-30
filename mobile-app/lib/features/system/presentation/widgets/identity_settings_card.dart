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
  final _window = TextEditingController();
  final _hold = TextEditingController();
  final _tail = TextEditingController();
  final _cap = TextEditingController();
  String? timesError;
  bool timesSaved = false;

  @override
  void dispose() {
    _window.dispose();
    _hold.dispose();
    _tail.dispose();
    _cap.dispose();
    super.dispose();
  }

  String _num(num v) => v == v.roundToDouble() ? v.round().toString() : v.toString();

  void _fillTimes(Map<String, dynamic> m) {
    _window.text = _num((m['reid_window_sec'] as num? ?? 0) / 60);
    _hold.text = _num((m['track_hold_ms'] as num? ?? 0) / 1000);
    _tail.text = _num(m['id_tail_sec'] as num? ?? 0);
    _cap.text = _num((m['incident_cap_sec'] as num? ?? 0) / 60);
  }

  /// Ranges mirror the server (ports.IdentitySettings); the server still validates.
  Future<void> _saveTimes() async {
    final window = double.tryParse(_window.text.trim());
    final hold = double.tryParse(_hold.text.trim());
    final tail = double.tryParse(_tail.text.trim());
    final cap = double.tryParse(_cap.text.trim());
    final bad = window == null || window < 0.5 || window > 1440
        ? 'Matching window: 0.5 to 1440 minutes.'
        : hold == null || hold < 0.5 || hold > 10
            ? 'Track hold: 0.5 to 10 seconds.'
            : tail == null || tail < 1 || tail > 300
                ? 'Recording after identification: 1 to 300 seconds.'
                : cap == null || cap < 0.5 || cap > 360
                    ? 'Safety stop: 0.5 to 360 minutes.'
                    : null;
    if (bad != null) {
      setState(() { timesError = bad; timesSaved = false; });
      return;
    }
    final cur = st!;
    setState(() { busy = true; timesError = null; timesSaved = false; });
    try {
      final r = await api.put(_path, body: {
        'face_matching': cur['face_matching'] == true,
        'cross_camera_linking': cur['cross_camera_linking'] == true,
        'reid_window_sec': (window! * 60).round(),
        'track_hold_ms': (hold! * 1000).round(),
        'id_tail_sec': tail!.round(),
        'incident_cap_sec': (cap! * 60).round(),
      });
      final m = Map<String, dynamic>.from(r as Map);
      if (mounted) setState(() { st = m; _fillTimes(m); timesSaved = true; });
    } catch (e) {
      if (mounted) setState(() => timesError = 'Could not save. Only an administrator can change this.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _timeField(TextEditingController c, String label, String hint) => SizedBox(
        width: 220,
        child: TextField(
          controller: c,
          enabled: !busy,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, helperText: hint, helperMaxLines: 3, counterText: ''),
        ),
      );
  IApiClient get api => sl<IApiClient>();

  String get _path => '/api/v1/sites/$siteId/identity-settings';

  Future<void> _load() async {
    try {
      final r = await api.get(_path);
      if (mounted) {
        final m = Map<String, dynamic>.from(r as Map);
        setState(() { st = m; _fillTimes(m); });
      }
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
            const SizedBox(height: 12),
            Text('Tracking and recording times', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text('When a violation starts, recording and a snapshot start at once and the person is followed, '
                'across cameras, until identified. Recording then stops after the time below. If nobody is identified '
                'the safety stop ends it and the violation stays Unknown.'),
            const SizedBox(height: 12),
            Wrap(spacing: 16, runSpacing: 12, children: [
              _timeField(_window, 'Cross-camera matching window (min)', 'A person who left one camera is matched to a new person on another inside this time'),
              _timeField(_hold, 'Same-camera track hold (s)', 'How long a hidden person keeps the same id'),
              _timeField(_tail, 'Keep recording after identification (s)', 'Then recording stops'),
              _timeField(_cap, 'Safety stop (min)', 'Total recording per violation across all cameras'),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              FilledButton(onPressed: busy ? null : _saveTimes, child: const Text('Save times')),
              const SizedBox(width: 12),
              if (timesSaved) const Text('Saved'),
              if (timesError != null) Flexible(child: Text(timesError!, style: theme.textTheme.bodyMedium)),
            ]),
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
