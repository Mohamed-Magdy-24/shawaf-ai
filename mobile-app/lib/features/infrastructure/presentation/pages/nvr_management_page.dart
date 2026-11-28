import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/password_field.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';

class NvrManagementPage extends StatefulWidget {
  const NvrManagementPage({super.key});
  @override
  State<NvrManagementPage> createState() => _NvrManagementPageState();
}

class _NvrManagementPageState extends State<NvrManagementPage> {
  final _name = TextEditingController(),
      _host = TextEditingController(),
      _port = TextEditingController(text: '554'),
      _user = TextEditingController(),
      _pass = TextEditingController(),
      _channels = TextEditingController();
  String _vendor = 'DAHUA';
  String? _site;
  Future<dynamic>? _inventory;
  bool _busy = false;
  final List<String> _results = [];
  IApiClient get api => sl<IApiClient>();
  void _load(String site) {
    _site = site;
    _inventory = sl.isRegistered<IApiClient>()
        ? api.get('/api/v1/sites/$site/nvrs')
        : Future.error(StateError('Backend unavailable'));
  }

  List<int> _selected() {
    final values =
        _channels.text.split(',').map((s) => int.tryParse(s.trim())).toList();
    if (values.isEmpty ||
        values.any((v) => v == null || v < 1 || v > 256) ||
        values.length > 64) {
      throw const FormatException();
    }
    return values.cast<int>().toSet().toList();
  }

  String _url(int channel) {
    final auth = _user.text.isEmpty
        ? ''
        : '${Uri.encodeComponent(_user.text)}:${Uri.encodeComponent(_pass.text)}@';
    final path = _vendor == 'DAHUA'
        ? '/cam/realmonitor?channel=$channel&subtype=0'
        : '/Streaming/Channels/${channel}01';
    return 'rtsp://$auth${_host.text.trim()}:${int.tryParse(_port.text) ?? 554}$path';
  }

  Future<void> _delete(String site, String nvrId, String name) async {
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.panel,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
        title: Text('Delete $name?', style: AppTypography.titleLarge),
        content: Text('Removes the saved NVR and its stored password. Cameras already added from it are not touched, but the NVR must have no cameras linked to it.', style: AppTypography.bodyMedium),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const Key('confirm-delete-nvr'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await api.delete('/api/v1/sites/$site/nvrs/$nvrId');
      if (!mounted) return;
      setState(() => _load(site));
      AppToast.show(context, 'NVR deleted.', icon: Icons.check_circle_outline);
    } catch (e) {
      if (mounted) AppToast.show(context, 'The NVR could not be deleted. It may still have cameras linked to it.', icon: Icons.error_outline);
    }
  }

  Future<void> _run(String site, bool save) async {
    List<int> channels;
    try {
      channels = _selected();
      if (_host.text.trim().isEmpty || _name.text.trim().isEmpty) {
        throw const FormatException();
      }
    } catch (_) {
      setState(() => _results.add(
          'Enter NVR name, host and comma-separated channels from 1 to 256 (at most 64 per operation).'));
      return;
    }
    setState(() {
      _busy = true;
      _results.clear();
    });
    String? nvrId;
    try {
      if (save) {
        final result = await api.post('/api/v1/sites/$site/nvrs', body: {
          'name': _name.text.trim(),
          'vendor': _vendor,
          'host_ip': _host.text.trim(),
          'port': int.tryParse(_port.text) ?? 554,
          'username': _user.text,
          'password': _pass.text
        });
        nvrId = ((result as Map)['nvr'] as Map)['nvr_id'] as String;
      }
      for (final channel in channels) {
        if (!mounted) break;
        try {
          if (save) {
            await api.post('/api/v1/sites/$site/cameras', body: {
              'camera_id': '${nvrId}_ch$channel',
              'nvr_id': nvrId,
              'name': '${_name.text.trim()} channel $channel',
              'rtsp_url': _url(channel)
            });
            if (mounted) {
              setState(() => _results.add(
                  'Channel $channel: camera row saved. Inference NOT started.'));
            }
          } else {
            final result = await api.post(
                '/api/v1/sites/$site/cameras/test-connection',
                body: {'rtsp_url': _url(channel)});
            final data = result as Map;
            final stages = data['stages'] as Map? ?? {};
            if (mounted) {
              setState(() => _results.add(
                  'Channel $channel: ${stages['frame_decoded'] == true ? 'real frame decoded' : 'NOT verified; failed stage ${data['failed_stage'] ?? 'unknown'}'}'));
            }
          }
        } catch (_) {
          if (mounted) {
            setState(() => _results.add(
                'Channel $channel: failed. No success assumed. Check permission, path, network and credentials.'));
          }
        }
      }
      if (save && mounted) setState(() => _load(site));
    } catch (_) {
      if (mounted) {
        setState(() => _results.add(
            'NVR save failed. Check backend encryption configuration, permission and input. No camera startup was requested.'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _host, _port, _user, _pass, _channels]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<SiteCubit, SiteState>(builder: (context, state) {
        if (state is! SiteLoaded) {
          return const Center(child: Text('Select a site first'));
        }
        final site = state.selectedSite.id;
        if (_site != site) _load(site);
        return Scaffold(
            appBar: AppBar(
                title: const Text('NVR inventory and channels'),
                actions: [
                  IconButton(
                      tooltip: 'Refresh inventory',
                      onPressed: () => setState(() => _load(site)),
                      icon: const Icon(Icons.refresh))
                ]),
            body: ListView(padding: const EdgeInsets.all(24), children: Reveal.stagger([
              const Text(
                  'Manual channel inventory, not automatic ONVIF discovery. Enter only channels you want to register. Saving never starts inference. Camera RTSP URLs are encrypted in the database. Back up the local encryption key separately. Each selected channel is independently saved/probed; failures are listed and may leave partial inventory.'),
              FutureBuilder<dynamic>(
                  future: _inventory,
                  builder: (context, s) {
                    if (s.hasError) {
                      return const Text(
                          'NVR inventory unavailable. No appliances are assumed.');
                    }
                    if (!s.hasData) return const LinearProgressIndicator();
                    final list = s.data as List? ?? [];
                    return Column(children: [
                      if (list.isEmpty)
                        const Text('No NVR records for this site.'),
                      for (final raw in list)
                        ListTile(
                            title: Text(
                                (raw as Map)['name']?.toString() ?? 'Unnamed'),
                            subtitle: Text(
                                '${raw['vendor']} | ${raw['host_ip']} | ${raw['nvr_id']}'),
                            trailing: IconButton(
                                key: Key('delete-nvr-${raw['nvr_id']}'),
                                tooltip: 'Delete this NVR',
                                onPressed: _busy ? null : () => _delete(site, raw['nvr_id'].toString(), raw['name']?.toString() ?? 'this NVR'),
                                icon: const Icon(Icons.delete_outline)))
                    ]);
                  }),
              const SizedBox(height: 16),
              TextField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'NVR name')),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                  initialValue: _vendor,
                  items: const [
                    DropdownMenuItem(value: 'DAHUA', child: Text('Dahua')),
                    DropdownMenuItem(
                        value: 'HIKVISION', child: Text('Hikvision'))
                  ],
                  onChanged:
                      _busy ? null : (v) => setState(() => _vendor = v!)),
              const SizedBox(height: 16),
              TextField(
                  controller: _host,
                  decoration:
                      const InputDecoration(labelText: 'NVR host / IP')),
              const SizedBox(height: 16),
              TextField(
                  controller: _port,
                  decoration:
                      const InputDecoration(labelText: 'RTSP TCP port')),
              const SizedBox(height: 16),
              TextField(
                  controller: _user,
                  decoration: const InputDecoration(
                      labelText: 'Username entered locally')),
              const SizedBox(height: 16),
              PasswordField(
                  controller: _pass,
                  decoration: const InputDecoration(
                      labelText: 'Password entered locally')),
              const SizedBox(height: 16),
              TextField(
                  controller: _channels,
                  decoration: const InputDecoration(
                      labelText: 'Channel numbers, comma separated',
                      helperText:
                          'For example 1,2,3. No channel is selected by default.')),
              const SizedBox(height: 16),
              Wrap(spacing: 12, runSpacing: 12, children: [
                OutlinedButton(
                    onPressed: _busy ? null : () => _run(site, false),
                    child: const Text('PROBE SELECTED CHANNELS')),
                ElevatedButton(
                    onPressed: _busy ? null : () => _run(site, true),
                    child: const Text('SAVE NVR + SELECTED CAMERAS')),
                OutlinedButton(
                    onPressed: () => context.go('/cameras'),
                    child: const Text('CHOOSE INFERENCE CAMERAS'))
              ]),
              const Text(
                  'Capacity is not measured. Start one camera from its detail page, verify real frames/events, then increase only after measuring load. Dahua uses channel/subtype=0, Hikvision main channel path. Use single-camera registration for alternate custom paths.'),
              if (_busy) const LinearProgressIndicator(),
              for (final result in _results)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(result)),
            ])));
      });
}
