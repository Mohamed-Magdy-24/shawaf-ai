import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';

/// Displays worker-reported runtime geometry, never a decorative zone example.
class SafetyZonesPage extends StatefulWidget {
  const SafetyZonesPage({super.key});
  @override
  State<SafetyZonesPage> createState() => _SafetyZonesPageState();
}

class _SafetyZonesPageState extends State<SafetyZonesPage> {
  String? _site;
  Future<dynamic>? _runtime;
  void _load(String site) {
    _site = site;
    _runtime = sl.isRegistered<IApiClient>()
        ? sl<IApiClient>().get('/api/v1/sites/$site/worker-runtime')
        : Future.error(StateError('Backend client not configured'));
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
            backgroundColor: AppColors.canvas,
            appBar: AppBar(title: const Text('Worker runtime zones'), actions: [
              IconButton(
                  tooltip: 'Refresh actual worker configuration',
                  icon: const Icon(Icons.refresh),
                  onPressed: () => setState(() => _load(site)))
            ]),
            body: FutureBuilder<dynamic>(
                future: _runtime,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                            'Worker runtime is unavailable. Active zones are unknown, not verified. Check the worker control service and selected site.'));
                  }
                  final result = snapshot.data as Map<String, dynamic>? ?? {};
                  final cameras = result['cameras'] as List? ?? [];
                  return ListView(padding: const EdgeInsets.all(24), children: Reveal.stagger([
                    const Text(
                        'Read directly from the worker at refresh time. This is not an editor. Polygon coordinates use decoded-frame pixels (currently 640 x 360). Whole-frame polygons cover all detected people and are not a drawn factory boundary.'),
                    const Text(
                        'Inference capacity is unmeasured. Enable one camera first and monitor decode FPS and event delivery. No camera starts just because it was saved.'),
                    Text(
                        'Model loaded: ${result['model_loaded'] == true ? 'yes' : 'no'}'),
                    if (cameras.isEmpty)
                      const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                              'No camera pipelines configured on this worker. No active zones reported.')),
                    for (final raw in cameras)
                      Builder(builder: (context) {
                        final cam = raw as Map<String, dynamic>;
                        final poly = cam['polygon'] as List? ?? [];
                        return Card(
                            child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text('Camera: ${cam['camera_id']}'),
                                      Text('Zone: ${cam['zone_id']}'),
                                      Text(
                                          'Pipeline: ${cam['running'] == true ? 'started' : 'stopped'} | Frames online: ${cam['online'] == true} | Decode FPS: ${cam['fps_decoded'] ?? 'Unknown'}'),
                                      Text(
                                          'Polygon: ${poly.map((p) => '(${(p as List).join(', ')})').join('; ')}'),
                                      const Text(
                                          'A started pipeline is not proof of event delivery. Confirm a real event and snapshot in the inbox.'),
                                    ])));
                      }),
                  ]));
                }));
      });
}
