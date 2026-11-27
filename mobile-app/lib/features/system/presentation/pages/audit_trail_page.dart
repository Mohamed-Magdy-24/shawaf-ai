import 'package:material_ui/material_ui.dart';
import '../../../../core/widgets/unavailable_page.dart';

class AuditTrailPage extends StatelessWidget {
  const AuditTrailPage({super.key});
  @override
  Widget build(BuildContext context) => const UnavailablePage(
      title: 'Platform audit trail',
      reason:
          'A real audit viewer and audit export are not connected to this screen. The old demonstration ledger and simulated export have been removed. Incident detail shows only its persisted workflow state.');
}
