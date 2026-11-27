import 'package:material_ui/material_ui.dart';
import '../../../../core/widgets/unavailable_page.dart';

class SecurityPage extends StatelessWidget {
  const SecurityPage({super.key});
  @override
  Widget build(BuildContext context) => const UnavailablePage(
      title: 'Security verification',
      reason:
          'Interactive security tests are not implemented here. Simulated RBAC denial, offline toggles and unverified architecture guarantees have been removed. Security approval requires real endpoint and tenant-isolation tests.');
}
