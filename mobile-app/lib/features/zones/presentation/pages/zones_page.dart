import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/camera_calibration.dart';
import '../../domain/entities/door.dart';
import '../../domain/entities/floor_map_data.dart';
import '../../domain/entities/zone.dart';
import '../cubit/zones_cubit.dart';
import '../widgets/floor_map_canvas.dart';
import '../widgets/zone_labels.dart';

/// The zones v2 home: every zone and door of the selected site drawn once
/// on the shared floor plan (metres), the lists that manage them, and the
/// calibration state of the site's cameras. Zones are never drawn on a
/// camera image — that was the old system's core problem.
class ZonesPage extends StatelessWidget {
  const ZonesPage({super.key});

  bool _canEdit(BuildContext context) {
    final auth = context.watch<AuthCubit>().state;
    return auth is AuthAuthenticated &&
        (auth.role == 'admin' || auth.role == 'operator');
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded) {
          final cubit = context.read<ZonesCubit>();
          final s = cubit.state;
          final loadedFor = s is ZonesLoaded
              ? s.data.siteId
              : (s is ZonesLoading ? s.data?.siteId : null);
          if (loadedFor != siteState.selectedSite.id) {
            cubit.load(siteState.selectedSite.id);
          }
        }
      },
      child: BlocBuilder<SiteCubit, SiteState>(
        builder: (context, siteState) {
          if (siteState is! SiteLoaded) {
            return const Center(child: Text('اختر موقعًا أولًا'));
          }
          final siteId = siteState.selectedSite.id;
          final canEdit = _canEdit(context);
          return BlocBuilder<ZonesCubit, ZonesState>(
            builder: (context, state) {
              if (state is ZonesInitial ||
                  (state is ZonesLoaded && state.data.siteId != siteId)) {
                context.read<ZonesCubit>().load(siteId);
              }
              final loading =
                  state is ZonesInitial || state is ZonesLoading;
              FloorMapData? data;
              if (state is ZonesLoaded) data = state.data;
              if (state is ZonesLoading) data = state.data;
              final error = state is ZonesError ? state.message : null;
              return ListView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
                children: [
                  Row(children: [
                    Expanded(
                        child: Text('خريطة المناطق والأبواب',
                            style: AppTypography.displayLarge
                                .copyWith(fontSize: 34))),
                    IconButton(
                      key: const Key('zones-v2-refresh'),
                      tooltip: 'تحديث',
                      onPressed: loading
                          ? null
                          : () => context.read<ZonesCubit>().load(siteId),
                      icon: const Icon(Icons.refresh),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  Text(
                    'المناطق مرسومة على خريطة أرضية المصنع بالمتر، وتسري بنفس الشكل على كل كاميرا ترى هذا الجزء من الأرض — لا تُرسم على صور الكاميرات ولا تتأثر بزاويتها.',
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  if (error != null)
                    SoftCard(
                      padding: AppSpacing.p20,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(error,
                                key: const Key('zones-v2-error'),
                                style: AppTypography.bodyMedium.copyWith(
                                    color: AppColors.textSecondary)),
                            const SizedBox(height: AppSpacing.sm),
                            OutlinedButton(
                              onPressed: () =>
                                  context.read<ZonesCubit>().load(siteId),
                              child: const Text('حاول مرة أخرى'),
                            ),
                          ]),
                    )
                  else if (data == null)
                    const LinearProgressIndicator()
                  else ...[
                    SoftCard(
                      padding: AppSpacing.p16,
                      child: FloorMapCanvas(
                        zones: data.zones,
                        doors: data.doors,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _ZonesSection(data: data, canEdit: canEdit),
                    const SizedBox(height: 16),
                    _DoorsSection(data: data, canEdit: canEdit),
                    const SizedBox(height: 16),
                    _CalibrationsSection(data: data, siteId: siteId),
                  ],
                  if (loading && data != null)
                    const Padding(
                        padding: EdgeInsets.all(12),
                        child: LinearProgressIndicator()),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget? action;

  const _SectionHeader({required this.title, required this.icon, this.action});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Icon(icon, color: AppColors.textSecondary),
      const SizedBox(width: AppSpacing.sm),
      Expanded(child: Text(title, style: AppTypography.titleLarge)),
      if (action != null) action!,
    ]);
  }
}

Future<bool> _confirmDelete(
    BuildContext context, String title, String body) async {
  final confirmed = await showAppDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('إلغاء')),
        FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('حذف')),
      ],
    ),
  );
  return confirmed == true;
}

class _ZonesSection extends StatelessWidget {
  final FloorMapData data;
  final bool canEdit;

  const _ZonesSection({required this.data, required this.canEdit});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _SectionHeader(
        title: 'المناطق',
        icon: Icons.crop_free_outlined,
        action: canEdit
            ? FilledButton.icon(
                key: const Key('zones-v2-add-zone'),
                onPressed: () => context.go('/zones-v2/zone/new'),
                icon: const Icon(Icons.add),
                label: const Text('منطقة جديدة'),
              )
            : null,
      ),
      const SizedBox(height: AppSpacing.sm),
      if (data.zones.isEmpty)
        Text(
          'لا توجد مناطق بعد على خريطة هذا الموقع. أنشئ أول منطقة بالضغط على «منطقة جديدة» ثم ارسم رؤوسها على الخريطة.',
          style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
        ),
      for (final zone in data.zones) ...[
        _ZoneCard(zone: zone, canEdit: canEdit),
        const SizedBox(height: AppSpacing.sm),
      ],
    ]);
  }
}

class _ZoneCard extends StatelessWidget {
  final Zone zone;
  final bool canEdit;

  const _ZoneCard({required this.zone, required this.canEdit});

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      padding: AppSpacing.p16,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(zoneTypeIcon(zone.type), color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(zone.name.isEmpty ? zoneTypeLabel(zone.type) : zone.name,
                style: AppTypography.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${zoneTypeLabel(zone.type)} · ${scheduleSummary(zone.schedule)}',
              style: AppTypography.bodySmall
                  .copyWith(color: AppColors.textSecondary),
            ),
            Text(
              'هامش الحدود ${zone.hysteresisM} م · زمن بقاء ${zone.minDwellSec} ث · ${zone.polygon.length} رؤوس',
              style:
                  AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
            ),
          ]),
        ),
        if (canEdit) ...[
          IconButton(
            tooltip: 'تعديل المنطقة',
            onPressed: () => context.go('/zones-v2/zone/${zone.id}'),
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: 'حذف المنطقة',
            onPressed: () async {
              final ok = await _confirmDelete(
                context,
                'حذف المنطقة؟',
                'ستُحذف منطقة «${zone.name}» من خريطة الموقع ولن تُفرض بعدها. لا يمكن التراجع.',
              );
              if (!ok || !context.mounted) return;
              final message =
                  await context.read<ZonesCubit>().deleteZone(zone.id);
              if (!context.mounted) return;
              AppToast.show(
                context,
                message ?? 'حُذفت المنطقة «${zone.name}».',
                icon: message == null
                    ? Icons.check_circle_outline
                    : Icons.info_outline,
              );
            },
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ]),
    );
  }
}

class _DoorsSection extends StatelessWidget {
  final FloorMapData data;
  final bool canEdit;

  const _DoorsSection({required this.data, required this.canEdit});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _SectionHeader(
        title: 'الأبواب',
        icon: Icons.sensor_door_outlined,
        action: canEdit
            ? FilledButton.icon(
                key: const Key('zones-v2-add-door'),
                onPressed: () => context.go('/zones-v2/door/new'),
                icon: const Icon(Icons.add),
                label: const Text('باب جديد'),
              )
            : null,
      ),
      const SizedBox(height: AppSpacing.sm),
      if (data.doors.isEmpty)
        Text(
          'لا توجد أبواب بعد. الباب خطّان على الأرض (خارجي وداخلي) — الاقتراب منه وحده لا يُحتسب دخولًا أبدًا.',
          style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
        ),
      for (final door in data.doors) ...[
        _DoorCard(door: door, canEdit: canEdit),
        const SizedBox(height: AppSpacing.sm),
      ],
    ]);
  }
}

class _DoorCard extends StatelessWidget {
  final Door door;
  final bool canEdit;

  const _DoorCard({required this.door, required this.canEdit});

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      padding: AppSpacing.p16,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.sensor_door_outlined, color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(door.name.isEmpty ? 'باب بدون اسم' : door.name,
                style: AppTypography.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'توقّف ${door.loiterSec} ث · نافذة تتابع ${door.tailgateWindowSec} ث${door.badgeControlled ? ' · باب ببطاقة دخول' : ''}',
              style: AppTypography.bodySmall
                  .copyWith(color: AppColors.textSecondary),
            ),
            Text(
              'الدخول = عبور الخط الخارجي ثم الداخلي بالترتيب. الاقتراب وحده لا يُحتسب دخولًا.',
              style:
                  AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
            ),
          ]),
        ),
        if (canEdit) ...[
          IconButton(
            tooltip: 'تعديل الباب',
            onPressed: () => context.go('/zones-v2/door/${door.id}'),
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: 'حذف الباب',
            onPressed: () async {
              final ok = await _confirmDelete(
                context,
                'حذف الباب؟',
                'سيُحذف باب «${door.name}» من خريطة الموقع ولن تُرصد عبوراته بعدها. لا يمكن التراجع.',
              );
              if (!ok || !context.mounted) return;
              final message =
                  await context.read<ZonesCubit>().deleteDoor(door.id);
              if (!context.mounted) return;
              AppToast.show(
                context,
                message ?? 'حُذف الباب «${door.name}».',
                icon: message == null
                    ? Icons.check_circle_outline
                    : Icons.info_outline,
              );
            },
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ]),
    );
  }
}

class _CalibrationsSection extends StatelessWidget {
  final FloorMapData data;
  final String siteId;

  const _CalibrationsSection({required this.data, required this.siteId});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const _SectionHeader(
        title: 'معايرة الكاميرات',
        icon: Icons.photo_camera_outlined,
      ),
      const SizedBox(height: AppSpacing.xs),
      Text(
        'المعايرة تربط صورة كل كاميرا بخريطة الأرضية عبر ٤ نقاط مطابقة على الأقل، فتُسقَط مواضع الأشخاص على الأرض بالمتر بدلًا من البكسل.',
        style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
      ),
      const SizedBox(height: AppSpacing.sm),
      if (data.calibrations.isEmpty)
        Text(
          'لا توجد كاميرات مسجّلة لهذا الموقع بعد.',
          style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted),
        ),
      for (final status in data.calibrations) ...[
        _CalibrationCard(status: status, siteId: siteId),
        const SizedBox(height: AppSpacing.sm),
      ],
    ]);
  }
}

class _CalibrationCard extends StatelessWidget {
  final CameraCalibrationStatus status;
  final String siteId;

  const _CalibrationCard({required this.status, required this.siteId});

  @override
  Widget build(BuildContext context) {
    final repro = status.reprojection;
    return SoftCard(
      padding: AppSpacing.p16,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(
          status.hasHomography
              ? Icons.check_circle_outline
              : Icons.photo_camera_outlined,
          color: AppColors.textSecondary,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(status.cameraName.isEmpty ? status.cameraId : status.cameraName,
                style: AppTypography.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            Text(
              status.hasHomography
                  ? 'مُعايرة · ${status.pointCount} نقاط مطابقة${repro == null ? '' : ' · خطأ إعادة إسقاط RMS ${repro.rmsM} م'}'
                  : status.pointCount > 0
                      ? 'غير مُعايرة بعد · ${status.pointCount} نقاط محفوظة'
                      : 'غير مُعايرة بعد',
              style: AppTypography.bodySmall
                  .copyWith(color: AppColors.textSecondary),
            ),
          ]),
        ),
        OutlinedButton(
          onPressed: () => context.go(
              '/zones-v2/calibration/${status.cameraId}?site=$siteId&name=${Uri.encodeComponent(status.cameraName)}'),
          child: const Text('معايرة'),
        ),
      ]),
    );
  }
}
