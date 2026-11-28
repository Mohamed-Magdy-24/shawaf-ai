import 'core/ui/edge_scrollbar.dart';
import 'package:material_ui/material_ui.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_controller.dart';
import 'core/router/app_router.dart';
import 'core/ui/theme_reveal.dart';

class ShawafApp extends StatefulWidget {
  const ShawafApp({super.key});

  @override
  State<ShawafApp> createState() => _ShawafAppState();
}

class _ShawafAppState extends State<ShawafApp> {
  @override
  void initState() {
    super.initState();
    ThemeController.instance.addListener(_onTheme);
    ThemeController.instance.restore();
  }

  @override
  void dispose() {
    ThemeController.instance.removeListener(_onTheme);
    super.dispose();
  }

  void _onTheme() => setState(() {});

  @override
  Widget build(BuildContext context) {
    return ThemeReveal(
        child: MaterialApp.router(
      key: ValueKey(ThemeController.instance.isDark),
      title: 'Shawaf AI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.current,
      scrollBehavior: const EdgeScrollBehavior(),
      routerConfig: appRouter,
    ));
  }
}
