import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../../video/presentation/widgets/webrtc_viewport.dart';
import '../widgets/camera_admin_actions.dart';
import '../widgets/zone_editor.dart';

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
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.go('/cameras'))),
        body: ListView(padding: const EdgeInsets.all(24), children: Reveal.stagger([
          if (cam == null)
            const Text(
                'No camera selected. Open a real camera record from Cameras.')
          else ...[
            Text('Camera ID: ${cam.id} | Site: ${cam.siteId}'),
            Text(
                'Target FPS: ${cam.fpsTargetLabel}. Last stored health: ${cam.healthStatus}, measured decode FPS: ${cam.currentFPS}. This record may be stale; player and worker runtime provide separate current states.'),
            const SizedBox(height: 16),
            Wrap(spacing: 12, runSpacing: 12, children: [
              FilterChip(
                  label: const Text('AI OVERLAY (sub stream)'),
                  selected: _overlayOn,
                  onSelected: (v) => setState(() {
                        _overlayOn = v;
                      })),
              OutlinedButton(
                  onPressed: () => setState(() => _playerKey = GlobalKey(debugLabel: 'camera-player')),
                  child: const Text('RECONNECT PLAYER')),
              ElevatedButton(
                  onPressed: _busy ? null : () => _inference('start'),
                  child: const Text('START INFERENCE')),
              OutlinedButton(
                  onPressed: _busy ? null : () => _inference('stop'),
                  child: const Text('STOP INFERENCE')),
              OutlinedButton(
                  onPressed: () => setState(() => _zoneMode = !_zoneMode),
                  child: Text(_zoneMode
                      ? 'BACK TO LIVE VIEW'
                      : 'DRAW RESTRICTED ZONE')),
              OutlinedButton(
                  onPressed: () => context.go('/zones'),
                  child: const Text('ALL SAVED ZONES')),
              CameraAdminActions(
                  camera: cam,
                  compact: true,
                  onDeleted: () {
                    if (mounted) context.go('/cameras');
                  }),
            ]),
            const SizedBox(height: 16),
            if (_zoneMode) ZoneEditor(camera: cam),
            // The live player stays mounted (hidden) while drawing a zone, so it never reconnects.
            Offstage(
                offstage: _zoneMode,
                child: WebRtcViewport(
                    key: _playerKey,
                    camera: cam,
                    streamProfile: _overlayOn ? 'sub' : 'main',
                    showBoundingBoxes: _overlayOn,
                    showTelemetryHud: true)),
            const SizedBox(height: 16),
            const SizedBox(height: 12),
            const Text(
                'No automatic inference on save. Capacity is not benchmarked: start one camera, then check decoded frames and a real event. START requests a pipeline; it does not prove successful inference.'),
            if (_message != null) Text(_message!),
          ],
        ])));
  }
}
