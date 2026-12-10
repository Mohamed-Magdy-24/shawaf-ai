import '../../../../core/ui/reveal.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../infrastructure/presentation/pages/safety_zones_page.dart';
import '../cubit/diagnostics_cubit.dart';

class SystemDiagnosticsPage extends StatefulWidget {
  const SystemDiagnosticsPage({super.key});
  @override
  State<SystemDiagnosticsPage> createState() => _SystemDiagnosticsPageState();
}

class _SystemDiagnosticsPageState extends State<SystemDiagnosticsPage> {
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
    context.read<DiagnosticsCubit>().load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('System status'), actions: [
        IconButton(
            tooltip: 'Refresh health',
            onPressed: () => context.read<DiagnosticsCubit>().load(force: true),
            icon: const Icon(AppIcons.refresh))
      ]),
      body: ListView(padding: const EdgeInsets.all(24), children: Reveal.stagger([
        BlocBuilder<DiagnosticsCubit, DiagnosticsState>(builder: (context, state) {
          final snapshot = switch (state) {
            DiagnosticsLoaded(snapshot: final s) => s,
            DiagnosticsLoading(snapshot: final s) => s,
            _ => null,
          };
          if (snapshot == null) {
            if (state is DiagnosticsError) {
              return const Text(
                  'Backend health unavailable. No service is assumed online.');
            }
            return const LinearProgressIndicator();
          }
          final data = snapshot.health;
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
