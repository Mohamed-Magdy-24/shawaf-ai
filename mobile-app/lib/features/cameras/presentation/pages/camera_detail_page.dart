import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../../video/presentation/widgets/webrtc_viewport.dart';
import '../widgets/camera_admin_actions.dart';
import '../widgets/zone_editor.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/theme/app_icons.dart';

class CameraDetailPage extends StatefulWidget {
  final Camera? camera;
  const CameraDetailPage({super.key, this.camera});
  @override
  State<CameraDetailPage> createState() => _CameraDetailPageState();
}

class _CameraDetailPageState extends State<CameraDetailPage> {
  String? _message;
  bool _busy = false;
  // A GlobalKey keeps the same player alive when the page rebuilds or the list around it shifts
  // (a message appearing, a button busy state). Only an explicit Reconnect makes a new one.
  GlobalKey _playerKey = GlobalKey(debugLabel: 'camera-player');
  bool _overlayOn = false;
  bool _zoneMode = false;
  final ValueNotifier<int> _unsavedPoints = ValueNotifier<int>(0);

  /// Runs [go], first asking when a drawn zone has not been saved: leaving would lose it and no alerts would be raised.
  Future<void> _leave(VoidCallback go) async {
    if (_unsavedPoints.value == 0) {
      go();
      return;
    }
    final ok = await showAppDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('Zone not saved'),
              content: const Text('You drew a zone but did not press SAVE ZONE. If you leave now it is lost and no zone alerts are raised.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay and save')),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Leave without saving')),
              ],
            ));
    if (ok == true && mounted) go();
  }

  @override
  void dispose() {
    _unsavedPoints.dispose();
    super.dispose();
  }

  Future<void> _inference(String action) async {
    final cam = widget.camera;
    if (cam == null) return;
    setState(() => _busy = true);
    try {
      await sl<IApiClient>().post(
          '/api/v1/sites/${cam.siteId}/cameras/${cam.id}/inference',
          body: {'action': action});
      if (mounted) {
        setState(() => _message =
            'Worker accepted the $action request. Check runtime zones and real events; accepted startup is not verified detection.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _message =
            'Inference action failed: ${cameraAdminErrorText(e)} No success is assumed.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cam = widget.camera;
    return Scaffold(
        appBar: AppBar(
            title: Text(cam?.name ?? 'Camera unavailable'),
            leading: IconButton(
                icon: const Icon(AppIcons.back),
                onPressed: () => _leave(() => context.go('/cameras')))),
        body: ListView(padding: const EdgeInsets.all(24), children: Reveal.stagger([
          if (cam == null)
            const Text(
                'No camera selected. Open one from Cameras.')
          else ...[
            Text('Camera ${cam.id} · ${_sentence(cam.healthLabel)}${cam.fpsSummary.isEmpty ? '' : ' · ${cam.fpsSummary}'}'),
            const Text('Status is the last stored reading and can be out of date.'),
            const SizedBox(height: 16),
            Wrap(spacing: 12, runSpacing: 12, children: [
              FilterChip(
                  label: const Text('AI overlay (sub stream)'),
                  selected: _overlayOn,
                  onSelected: (v) => setState(() {
                        _overlayOn = v;
                      })),
              OutlinedButton(
                  onPressed: () => setState(() => _playerKey = GlobalKey(debugLabel: 'camera-player')),
                  child: const Text('Reconnect player')),
              ElevatedButton(
                  onPressed: _busy ? null : () => _inference('start'),
                  child: const Text('Start detection')),
              OutlinedButton(
                  onPressed: _busy ? null : () => _inference('stop'),
                  child: const Text('Stop detection')),
              OutlinedButton(
                  onPressed: () => _leave(() => setState(() => _zoneMode = !_zoneMode)),
                  child: Text(_zoneMode
                      ? 'Back to live view'
                      : 'Draw restricted zone')),
              OutlinedButton(
                  onPressed: () => _leave(() => context.go('/zones')),
                  child: const Text('All saved zones')),
              CameraAdminActions(
                  camera: cam,
                  compact: true,
                  onDeleted: () {
                    if (mounted) context.go('/cameras');
                  }),
            ]),
            const SizedBox(height: 16),
            if (_zoneMode) ZoneEditor(camera: cam, unsavedPoints: _unsavedPoints),
            // The live player stays mounted (hidden) while drawing a zone, so it never reconnects.
            Offstage(
                offstage: _zoneMode,
                // Capped width keeps a 16:9 picture from filling the whole screen height.
                child: Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 960),
                        child: WebRtcViewport(
                            key: _playerKey,
                            camera: cam,
                            streamProfile: 'main',
                            showBoundingBoxes: _overlayOn,
                            showTelemetryHud: true)))),
            const SizedBox(height: 16),
            const SizedBox(height: 12),
            const Text(
                'No automatic inference on save. Capacity is not benchmarked: start one camera, then check decoded frames and a real event. START requests a pipeline; it does not prove successful inference.'),
            if (_message != null) Text(_message!),
          ],
        ])));
  }
}

/// "NO WORKER SIGNAL" -> "No worker signal" for running text.
String _sentence(String label) =>
    label.isEmpty ? label : label[0].toUpperCase() + label.substring(1).toLowerCase();
