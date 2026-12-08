import 'package:material_ui/material_ui.dart';

import '../../domain/entities/zone.dart';
import '../../../../core/theme/app_icons.dart';

/// Presentation mapping for zone types: an icon and an Arabic label each.
/// Types are told apart by icon + label + stroke style on the map — never
/// by colour; the theme's single chromatic token stays reserved for live
/// violation marks.
IconData zoneTypeIcon(ZoneType type) => switch (type) {
      ZoneType.smokingAllowed => AppIcons.smokingAllowed,
      ZoneType.smokingForbidden => AppIcons.smokingForbidden,
      ZoneType.restrictedEntry => AppIcons.blocked,
      ZoneType.ppeRequired => AppIcons.safetyRules,
      ZoneType.vehicleOnly => AppIcons.vehicle,
      ZoneType.pedestrianWalkway => AppIcons.pedestrian,
      ZoneType.loiteringWatch => AppIcons.responseUptime,
    };

String zoneTypeLabel(ZoneType type) => switch (type) {
      ZoneType.smokingAllowed => 'تدخين مسموح',
      ZoneType.smokingForbidden => 'تدخين ممنوع',
      ZoneType.restrictedEntry => 'دخول مقيّد',
      ZoneType.ppeRequired => 'معدّات وقاية إلزامية',
      ZoneType.vehicleOnly => 'مركبات فقط',
      ZoneType.pedestrianWalkway => 'ممر مشاة',
      ZoneType.loiteringWatch => 'مراقبة توقّف',
    };

/// Weekday names in engine order (Monday = 0 .. Sunday = 6).
const List<String> kWeekdayLabels = [
  'الاثنين',
  'الثلاثاء',
  'الأربعاء',
  'الخميس',
  'الجمعة',
  'السبت',
  'الأحد',
];

const List<String> kWeekdayShortLabels = [
  'إثنين',
  'ثلاثاء',
  'أربعاء',
  'خميس',
  'جمعة',
  'سبت',
  'أحد',
];

String formatMinutesOfDay(int minutes) {
  final h = (minutes ~/ 60).toString().padLeft(2, '0');
  final m = (minutes % 60).toString().padLeft(2, '0');
  return '$h:$m';
}

/// Parses an "HH:MM" wall-clock time into minutes since midnight.
int? parseMinutesOfDay(String text) {
  final parts = text.trim().split(':');
  if (parts.length != 2) return null;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
    return null;
  }
  return h * 60 + m;
}

/// One-line Arabic summary of when a zone is active.
String scheduleSummary(ZoneSchedule schedule) {
  if (schedule.alwaysActive) return 'نشطة دائمًا';
  return [
    for (final w in schedule.windows)
      '${formatMinutesOfDay(w.startMin)}–${formatMinutesOfDay(w.endMin)}'
          '${w.days == null ? ' · كل الأيام' : ' · ${[for (final d in (w.days!.toList()..sort())) kWeekdayShortLabels[d]].join('، ')}'}'
          '${w.wrapsMidnight ? ' · يمتد بعد منتصف الليل' : ''}'
  ].join('؛ ');
}
