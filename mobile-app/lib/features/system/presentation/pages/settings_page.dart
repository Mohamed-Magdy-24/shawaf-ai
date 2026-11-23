import 'package:flutter/material.dart';
import '../../../../core/widgets/unavailable_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext context) => const UnavailablePage(
      title: 'Settings and users',
      reason:
          'In-app policy editing, user administration and session controls are not implemented. No policy count, session identity or encryption status is asserted here. Deployment configuration is managed outside this page.');
}
