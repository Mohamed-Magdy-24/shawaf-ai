import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/segmented.dart';
import '../../../zones/domain/entities/zone.dart';
import '../../domain/entities/person_role.dart';

/// English presentation labels for the roles feature.
///
/// The shipped Shawaf app UI is English; the zones feature's own label
/// helpers (`zone_labels.dart`) are Arabic, so roles screens take only the
/// zone-type icon from there and every word from here.

/// English name of a zone type, as shown on role rule cards.
String zoneTypeEnglishLabel(ZoneType type) => switch (type) {
      ZoneType.smokingAllowed => 'Smoking allowed',
      ZoneType.smokingForbidden => 'Smoking forbidden',
      ZoneType.restrictedEntry => 'Restricted entry',
      ZoneType.ppeRequired => 'PPE required',
      ZoneType.vehicleOnly => 'Vehicle only',
      ZoneType.pedestrianWalkway => 'Pedestrian walkway',
      ZoneType.loiteringWatch => 'Loitering watch',
    };

/// English name of a role-rule violation code, as counted in the shadow
/// preview. Unknown codes are humanized rather than shown raw, so a new
/// engine code still reads as words before it gets a label here.
String ruleCodeLabel(String code) => switch (code) {
      'zone_access_denied' => 'Zone access denied',
      'ppe_mask_missing' => 'Mask missing',
      'ppe_hairnet_missing' => 'Hairnet missing',
      'dwell_over_limit' => 'Dwell over limit',
      _ => _humanize(code),
    };

/// English name of an unknown-person alert severity.
String severityLabel(String severity) => switch (severity) {
      'routine' => 'Routine',
      'elevated' => 'Elevated',
      'critical' => 'Critical',
      'high' => 'High',
      'medium' => 'Medium',
      'low' => 'Low',
      'info' => 'Info',
      _ => _humanize(severity),
    };

/// Dwell-limit label (slice 6 semantics): null inherits the door
/// threshold, 0 is explicitly no limit, positive is minutes.
String dwellLimitLabel(int? minutes) => switch (minutes) {
      null => 'Inherit door threshold',
      0 => 'No limit',
      _ => '$minutes min',
    };

String _humanize(String code) {
  final words = code.trim().replaceAll('_', ' ');
  if (words.isEmpty) return code;
  return words[0].toUpperCase() + words.substring(1);
}

const List<String> _weekdayShortLabels = [
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
  'Sun',
];

String _formatMinutesOfDay(int minutes) {
  final h = (minutes ~/ 60).toString().padLeft(2, '0');
  final m = (minutes % 60).toString().padLeft(2, '0');
  return '$h:$m';
}

/// One-line English summary of a rule schedule: null inherits from the
/// next level up, an empty window list is always active, otherwise each
/// window's days and wall-clock span.
String scheduleSummaryEnglish(ZoneSchedule? schedule) {
  if (schedule == null) return 'Inherit';
  if (schedule.alwaysActive) return 'Always active';
  return [
    for (final w in schedule.windows)
      '${_formatMinutesOfDay(w.startMin)}–${_formatMinutesOfDay(w.endMin)}'
          '${w.days == null ? ' · Every day' : ' · ${[
              for (final d in (w.days!.toList()..sort())) _weekdayShortLabels[d]
            ].join(', ')}'}'
          '${w.wrapsMidnight ? ' · Past midnight' : ''}',
  ].join('; ');
}

/// Three-way access selector for a rule override: inherit the resolved
/// value from the level above, or pin allowed / denied at this level.
class AccessTriState extends StatelessWidget {
  final RoleAccess? value;
  final ValueChanged<RoleAccess?> onChanged;
  final String inheritLabel;

  const AccessTriState({
    super.key,
    required this.value,
    required this.onChanged,
    this.inheritLabel = 'Inherit',
  });

  @override
  Widget build(BuildContext context) {
    return _TriStatePills<RoleAccess>(
      value: value,
      inheritLabel: inheritLabel,
      trueValue: RoleAccess.allowed,
      trueLabel: RoleAccess.allowed.label,
      falseValue: RoleAccess.denied,
      falseLabel: RoleAccess.denied.label,
      onChanged: onChanged,
    );
  }
}

/// Three-way boolean selector for a rule override (mask / hairnet):
/// inherit, or pin the requirement on or off at this level.
class BoolTriState extends StatelessWidget {
  final bool? value;
  final ValueChanged<bool?> onChanged;
  final String trueLabel;
  final String falseLabel;
  final String inheritLabel;

  const BoolTriState({
    super.key,
    required this.value,
    required this.onChanged,
    required this.trueLabel,
    required this.falseLabel,
    this.inheritLabel = 'Inherit',
  });

  @override
  Widget build(BuildContext context) {
    return _TriStatePills<bool>(
      value: value,
      inheritLabel: inheritLabel,
      trueValue: true,
      trueLabel: trueLabel,
      falseValue: false,
      falseLabel: falseLabel,
      onChanged: onChanged,
    );
  }
}

/// The shared pill row behind the tri-state selectors, built from the
/// app's [FilterPill] so selection reads exactly like every other filter
/// in the product. Wraps instead of overflowing on narrow cards.
class _TriStatePills<T> extends StatelessWidget {
  final T? value;
  final String inheritLabel;
  final T trueValue;
  final String trueLabel;
  final T falseValue;
  final String falseLabel;
  final ValueChanged<T?> onChanged;

  const _TriStatePills({
    required this.value,
    required this.inheritLabel,
    required this.trueValue,
    required this.trueLabel,
    required this.falseValue,
    required this.falseLabel,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        FilterPill(
          label: inheritLabel,
          active: value == null,
          onTap: () => onChanged(null),
        ),
        FilterPill(
          label: trueLabel,
          active: value == trueValue,
          onTap: () => onChanged(trueValue),
        ),
        FilterPill(
          label: falseLabel,
          active: value == falseValue,
          onTap: () => onChanged(falseValue),
        ),
      ],
    );
  }
}

/// A person's role as a small badge pill, for registry rows and detail
/// headers wherever the assigned role is named.
class RoleChip extends StatelessWidget {
  final String name;

  const RoleChip({super.key, required this.name});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: AppSpacing.pillPadding,
      decoration: BoxDecoration(
        color: AppColors.pillInactiveBg,
        borderRadius: AppRadius.pillAll,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(AppIcons.idBadge,
            size: AppSpacing.lg, color: AppColors.pillInactiveFg),
        const SizedBox(width: AppSpacing.xs),
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.labelLarge
                .copyWith(color: AppColors.pillInactiveFg),
          ),
        ),
      ]),
    );
  }
}
