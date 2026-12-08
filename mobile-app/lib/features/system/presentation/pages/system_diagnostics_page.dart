import 'dart:convert';
import '../../../../core/ui/reveal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import '../../../../core/config/app_config.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_card.dart';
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

  static String _statusLabel(Object? v) => switch (v?.toString().toUpperCase()) {
        'SERVING' || 'UP' => 'Running',
        null => 'Unknown',
        final other => other,
      };

  static String _uptime(Object? seconds) {
    final s = (seconds is num) ? seconds.floor() : null;
    if (s == null) return 'Unknown';
    final d = Duration(seconds: s);
    if (d.inDays > 0) return '${d.inDays} d ${d.inHours % 24} h';
    if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min';
    if (d.inMinutes > 0) return '${d.inMinutes} min';
    return '${d.inSeconds} s';
  }

  Widget _fact(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        SizedBox(width: 140, child: Text(label, style: AppTypography.bodySmall)),
        Text(value, style: AppTypography.titleSmall),
      ]));

  @override
  void initState() {
    super.initState();
    _health = _fetch();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('System status'), actions: [
        IconButton(
            tooltip: 'Refresh health',
            onPressed: () => setState(() => _health = _fetch()),
            icon: const Icon(AppIcons.refresh))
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
              return AppCard(
                  padding: AppSpacing.p20,
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _fact('Server', _statusLabel(data['status'])),
                        _fact('Database', _statusLabel(components['postgres'])),
                        _fact('Running for', _uptime(data['uptime_sec'])),
                        AppSpacing.vGap8,
                        Text(
                            'Container count, memory use and response times are not measured here.',
                            style: AppTypography.bodySmall),
                      ]));
            }),
        const SizedBox(height: 16),
        ElevatedButton(
            onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SafetyZonesPage())),
            child: const Text('Open actual worker runtime')),
      ])));
}
