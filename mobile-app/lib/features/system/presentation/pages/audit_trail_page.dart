import 'package:material_ui/material_ui.dart';
import '../../../../core/widgets/unavailable_page.dart';

class AuditTrailPage extends StatelessWidget {
  const AuditTrailPage({super.key});
  @override
  Widget build(BuildContext context) => const UnavailablePage(
      title: 'Audit trail',
      reason:
          'There is no audit viewer in this version. Each violation shows its own review state on its detail page.');
}
