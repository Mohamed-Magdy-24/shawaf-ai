import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/password_field.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/di/service_locator.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/infrastructure_snapshot.dart';
import '../../domain/entities/nvr_record.dart';
import '../../domain/repositories/infrastructure_repository.dart';
import '../cubit/infrastructure_nvrs_cubit.dart';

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
  bool _busy = false;
  final List<String> _results = [];
  IInfrastructureRepository get _repository => sl<IInfrastructureRepository>();
  void _reload(String site) =>
      context.read<InfrastructureNvrsCubit>().load(site, force: true);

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
      await _repository.deleteNvr(site, nvrId);
      if (!mounted) return;
      _reload(site);
      AppToast.show(context, 'NVR deleted.', icon: AppIcons.success);
    } catch (e) {
      if (mounted) AppToast.show(context, 'The NVR could not be deleted. It may still have cameras linked to it.', icon: AppIcons.error);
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
        nvrId = await _repository.createNvr(site,
            name: _name.text.trim(),
            vendor: _vendor,
            host: _host.text.trim(),
            port: int.tryParse(_port.text) ?? 554,
            username: _user.text,
            password: _pass.text);
      }
      for (final channel in channels) {
        if (!mounted) break;
        try {
          if (save) {
            await _repository.addCamera(site,
                cameraId: '${nvrId}_ch$channel',
                nvrId: nvrId!,
                name: '${_name.text.trim()} channel $channel',
                rtspUrl: _url(channel));
            if (mounted) {
              setState(() => _results.add(
                  'Channel $channel: camera row saved. Inference NOT started.'));
            }
          } else {
            final data =
                await _repository.testCameraConnection(site, _url(channel));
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
      if (save && mounted) _reload(site);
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
        final nvrsState = context.watch<InfrastructureNvrsCubit>().state;

        InfrastructureNvrsSnapshot? snapshot;
        if (nvrsState is InfrastructureNvrsLoaded) snapshot = nvrsState.snapshot;
        if (nvrsState is InfrastructureNvrsLoading) snapshot = nvrsState.snapshot;
        final forSite = snapshot != null && snapshot.siteId == site;

        // First visit, a site switch and a settled failure each (re)load
        // the inventory; a load already in flight is left alone, and
        // after a failure the cubit itself refuses to retry inside its
        // cooldown (Refresh, a save and a deletion ask with force).
        if (nvrsState is InfrastructureNvrsInitial ||
            nvrsState is InfrastructureNvrsError ||
            (nvrsState is! InfrastructureNvrsLoading && !forSite)) {
          context.read<InfrastructureNvrsCubit>().load(site);
        }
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text('NVRs and channels',
                                      style: AppTypography.displayLarge
                                          .copyWith(fontSize: AppTypography.pageTitleSize)),
                                  AppSpacing.vGap4,
                                  Text(
                                    'Register the recorder channels this site uses.',
                                    style: AppTypography.bodySmall,
                                  ),
                                ])),
                            IconButton(
                                tooltip: 'Refresh inventory',
                                onPressed: () => _reload(site),
                                icon: const Icon(AppIcons.refresh))
                          ]),
                      AppSpacing.vGap20,
                      AppCard(
                          padding: AppSpacing.p20,
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Registered recorders',
                                    style: AppTypography.titleMedium),
                                AppSpacing.vGap8,
                                Builder(builder: (context) {
                                      if (nvrsState is InfrastructureNvrsError &&
                                          !forSite) {
                                        return Text('NVR list unavailable.',
                                            style: AppTypography.bodySmall);
                                      }
                                      if (!forSite) {
                                        return const LinearProgressIndicator();
                                      }
                                      final list = snapshot?.nvrs ?? const <NvrRecord>[];
                                      return Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            if (list.isEmpty)
                                              Text(
                                                  'No NVR records for this site.',
                                                  style: AppTypography.bodySmall
                                                      .copyWith(
                                                          color: AppColors
                                                              .muted)),
                                            for (final nvr in list)
                                              ListTile(
                                                  contentPadding:
                                                      EdgeInsets.zero,
                                                  title: Text(
                                                      nvr.name ??
                                                          'Unnamed',
                                                      style: AppTypography
                                                          .titleSmall),
                                                  subtitle: Text(
                                                      '${nvr.vendor} | ${nvr.hostIp} | ${nvr.id}',
                                                      style: AppTypography
                                                          .bodySmall),
                                                  trailing: IconButton(
                                                      key: Key(
                                                          'delete-nvr-${nvr.id}'),
                                                      tooltip:
                                                          'Delete this NVR',
                                                      onPressed: _busy
                                                          ? null
                                                          : () => _delete(
                                                              site,
                                                              nvr.id
                                                                  .toString(),
                                                              nvr.name ??
                                                                  'this NVR'),
                                                      icon: const Icon(Icons
                                                          .delete_outline)))
                                          ]);
                                    }),
                              ])),
                      AppSpacing.vGap20,
                      AppCard(
                          padding: AppSpacing.p20,
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Add a recorder',
                                    style: AppTypography.titleMedium),
                                AppSpacing.vGap4,
                                Text(
                                    'Add the channels you want to register. Nothing is discovered automatically, and saving never starts detection. Camera addresses are stored encrypted, so back up the encryption key separately. Each channel is saved on its own; any that fail are listed below.',
                                    style: AppTypography.bodySmall),
                                AppSpacing.vGap16,
                                TextField(
                                    controller: _name,
                                    decoration: const InputDecoration(
                                        labelText: 'NVR name')),
                                AppSpacing.vGap16,
                                DropdownButtonFormField<String>(
                                    initialValue: _vendor,
                                    decoration: const InputDecoration(
                                        labelText: 'Vendor'),
                                    items: const [
                                      DropdownMenuItem(
                                          value: 'DAHUA',
                                          child: Text('Dahua')),
                                      DropdownMenuItem(
                                          value: 'HIKVISION',
                                          child: Text('Hikvision'))
                                    ],
                                    onChanged: _busy
                                        ? null
                                        : (v) =>
                                            setState(() => _vendor = v!)),
                                AppSpacing.vGap16,
                                TextField(
                                    controller: _host,
                                    decoration: const InputDecoration(
                                        labelText: 'NVR host / IP')),
                                AppSpacing.vGap16,
                                TextField(
                                    controller: _port,
                                    decoration: const InputDecoration(
                                        labelText: 'RTSP TCP port')),
                                AppSpacing.vGap16,
                                TextField(
                                    controller: _user,
                                    decoration: const InputDecoration(
                                        labelText: 'Username entered locally')),
                                AppSpacing.vGap16,
                                PasswordField(
                                    controller: _pass,
                                    decoration: const InputDecoration(
                                        labelText:
                                            'Password entered locally')),
                                AppSpacing.vGap16,
                                TextField(
                                    controller: _channels,
                                    decoration: const InputDecoration(
                                        labelText:
                                            'Channel numbers, comma separated',
                                        helperText:
                                            'For example 1,2,3. No channel is selected by default.')),
                                AppSpacing.vGap20,
                                Wrap(spacing: 12, runSpacing: 12, children: [
                                  AppButton(
                                      label: 'Probe selected channels',
                                      variant: ButtonVariant.outlined,
                                      onPressed: _busy
                                          ? null
                                          : () => _run(site, false)),
                                  AppButton(
                                      label: 'Save NVR and selected cameras',
                                      variant: ButtonVariant.primary,
                                      onPressed: _busy
                                          ? null
                                          : () => _run(site, true)),
                                  AppButton(
                                      label: 'Choose cameras for detection',
                                      variant: ButtonVariant.outlined,
                                      onPressed: () => context.go('/cameras'))
                                ]),
                                AppSpacing.vGap12,
                                Text(
                                    'Start one camera first and check that frames and events arrive before adding more. Dahua uses channel and subtype 0, Hikvision its main channel path. For a custom path, add the camera on its own.',
                                    style: AppTypography.bodySmall
                                        .copyWith(color: AppColors.muted)),
                                if (_busy) ...[
                                  AppSpacing.vGap12,
                                  const LinearProgressIndicator(),
                                ],
                                if (_results.isNotEmpty) ...[
                                  AppSpacing.vGap16,
                                  Text('Results',
                                      style: AppTypography.titleSmall),
                                  AppSpacing.vGap8,
                                  for (final result in _results)
                                    Padding(
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 4),
                                        child: Text(result,
                                            style: AppTypography.bodySmall)),
                                ],
                              ])),
                    ]))));
      });
}

