import 'dart:convert';
import '../../../../core/ui/reveal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import '../../../../core/config/app_config.dart';
import '../../../infrastructure/presentation/pages/safety_zones_page.dart';

class SystemDiagnosticsPage extends StatefulWidget {
  const SystemDiagnosticsPage({super.key});
  @override
  State<SystemDiagnosticsPage> createState() => _SystemDiagnosticsPageState();
}

class _SystemDiagnosticsPageState extends State<SystemDiagnosticsPage> {
  Future<Map<String, dynamic>>? _health;
  Future<Map<String, dynamic>> _fetch() async {
    final r = await http
        .get(Uri.parse('${AppConfig.apiBaseUrl}/healthz'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) throw StateError('health failed');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  @override
  void initState() {
    super.initState();
    _health = _fetch();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Measured system status'), actions: [
        IconButton(
            tooltip: 'Refresh health',
            onPressed: () => setState(() => _health = _fetch()),
            icon: const Icon(Icons.refresh))
      ]),
      body: ListView(padding: const EdgeInsets.all(24), children: Reveal.stagger([
        FutureBuilder<Map<String, dynamic>>(
            future: _health,
            builder: (context, s) {
              if (s.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              if (s.hasError) {
                return const Text(
                    'Backend health unavailable. No service is assumed online.');
              }
              final data = s.data ?? {};
              final components = data['components'] as Map? ?? {};
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Backend response: ${data['status']}'),
                    Text('Uptime seconds: ${data['uptime_sec']}'),
                    Text(
                        'PostgreSQL measured connection: ${components['postgres'] ?? 'Unknown'}'),
                    const Text(
                        'Container count, RSS, latency percentiles and service watchdog state are not measured by this screen.')
                  ]);
            }),
        const SizedBox(height: 16),
        ElevatedButton(
            onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SafetyZonesPage())),
            child: const Text('Open actual worker runtime')),
      ])));
}
