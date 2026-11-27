import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../../models/models.dart';
import '../theme/app_theme.dart';

class PaletteEntry {
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback run;
  const PaletteEntry(this.title, this.subtitle, this.icon, this.run);
}

/// Cmd/Ctrl+K palette. Pages are fixed; cameras and violations come from live app state.
Future<void> showCommandPalette(BuildContext context, {required List<PaletteEntry> pages, required List<Camera> cameras, required List<SurveillanceEvent> violations}) {
  final router = GoRouter.of(context);
  final all = <PaletteEntry>[
    ...pages,
    for (final c in cameras) PaletteEntry(c.name, 'Camera', Icons.videocam_outlined, () => router.go('/cameras')),
    for (final v in violations.take(30))
      PaletteEntry(v.label, '${v.cameraName ?? v.cameraId} · ${v.state.toLowerCase()}', Icons.warning_amber_rounded, () => router.push('/alerts/${v.id}', extra: v)),
  ];
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close search',
    barrierColor: AppColors.scrimLight,
    transitionDuration: AppMotion.base,
    pageBuilder: (ctx, a, b) => _Palette(entries: all),
    transitionBuilder: (ctx, a, b, child) => FadeTransition(
      opacity: a,
      child: ScaleTransition(scale: Tween(begin: 0.97, end: 1.0).animate(CurvedAnimation(parent: a, curve: AppMotion.emphasized)), child: child),
    ),
  );
}

class _Palette extends StatefulWidget {
  final List<PaletteEntry> entries;
  const _Palette({required this.entries});
  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final shown = widget.entries.where((e) => q.isEmpty || e.title.toLowerCase().contains(q) || e.subtitle.toLowerCase().contains(q)).take(12).toList();
    return Align(
      alignment: const Alignment(0, -0.5),
      child: Material(
        color: AppColors.panel,
        borderRadius: AppRadius.cardAll,
        elevation: 0,
        child: Container(
          key: const Key('command-palette'),
          width: 560,
          constraints: const BoxConstraints(maxHeight: 460),
          decoration: BoxDecoration(borderRadius: AppRadius.cardAll, boxShadow: AppShadows.floating),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: TextField(
                autofocus: true,
                onChanged: (v) => setState(() => _q = v),
                onSubmitted: (_) {
                  if (shown.isEmpty) return;
                  Navigator.of(context).pop();
                  WidgetsBinding.instance.addPostFrameCallback((_) => shown.first.run());
                },
                style: AppTypography.bodyLarge,
                decoration: InputDecoration(border: InputBorder.none, hintText: 'Search pages, cameras, violations', hintStyle: AppTypography.bodyLarge.copyWith(color: AppColors.textMuted), prefixIcon: Icon(Icons.search_rounded, color: AppColors.textMuted)),
              ),
            ),
            Divider(height: 1, color: AppColors.borderline),
            Flexible(
              child: shown.isEmpty
                  ? Padding(padding: const EdgeInsets.all(28), child: Text('Nothing matches "$_q"', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted)))
                  : ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(8),
                      children: [
                        for (final e in shown)
                          ListTile(
                            dense: true,
                            shape: const RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
                            leading: Icon(e.icon, size: 18, color: AppColors.textSecondary),
                            title: Text(e.title, style: AppTypography.titleSmall),
                            subtitle: Text(e.subtitle, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                            onTap: () {
                              Navigator.of(context).pop();
                              WidgetsBinding.instance.addPostFrameCallback((_) => e.run());
                            },
                          ),
                      ],
                    ),
            ),
          ]),
        ),
      ),
    );
  }
}
