import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// A capability boundary, never a simulated success or fabricated telemetry.
class UnavailablePage extends StatelessWidget {
  final String title;
  final String reason;
  const UnavailablePage({super.key, required this.title, required this.reason});
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        const Icon(Icons.info_outline, size: 36),
        const SizedBox(height: 16),
        const Text('Not available in this build',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        Text(reason),
        const SizedBox(height: 24),
        Wrap(spacing: 12, runSpacing: 12, children: [
          OutlinedButton(
              onPressed: () => context.go('/overview'),
              child: const Text('Dashboard')),
          OutlinedButton(
              onPressed: () => context.go('/inbox'),
              child: const Text('Real incident records'))
        ]),
      ]));
}
