import 'package:material_ui/material_ui.dart';
import '../../../../core/widgets/unavailable_page.dart';

class SecurityPage extends StatelessWidget {
  const SecurityPage({super.key});
  @override
  Widget build(BuildContext context) => const UnavailablePage(
      title: 'Security',
      reason:
          'Security checks are not run from the app in this version.');
}
