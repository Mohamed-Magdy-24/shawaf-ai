/// The name and rules an operator gives a drawn zone. It mirrors what the backend stores and
/// enforces; every field shown in the app comes from it.
class ZoneRule {
  static const forbidden = 'FORBIDDEN';
  static const authorizedOnly = 'AUTHORIZED_ONLY';
  static const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  final String name;
  final String mode;
  final String label;

  /// 0 = Monday ... 6 = Sunday.
  final Set<int> days;

  /// "HH:MM" in the site's timezone; both null means all day.
  final String? from, to;

  /// Only for [authorizedOnly]: departments allowed inside. Empty means any enrolled employee.
  final List<String> departments;

  const ZoneRule({
    this.name = '',
    this.mode = forbidden,
    this.label = '',
    this.days = const {0, 1, 2, 3, 4, 5, 6},
    this.from,
    this.to,
    this.departments = const [],
  });

  factory ZoneRule.fromJson(dynamic j) {
    if (j is! Map) return const ZoneRule();
    String? clock(dynamic v) => v is String && v.isNotEmpty ? v : null;
    return ZoneRule(
      name: j['name'] is String ? j['name'] as String : '',
      mode: j['rule_mode'] == authorizedOnly ? authorizedOnly : forbidden,
      label: j['rule_label'] is String ? j['rule_label'] as String : '',
      days: {
        for (final d in (j['days'] is List ? j['days'] as List : const []))
          if (d is int && d >= 0 && d <= 6) d
      },
      from: clock(j['from']),
      to: clock(j['to']),
      departments: [
        for (final d in (j['allowed_departments'] is List
            ? j['allowed_departments'] as List
            : const []))
          if (d is String && d.trim().isNotEmpty) d.trim()
      ],
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name.trim(),
        'rule_mode': mode,
        'rule_label': label.trim(),
        'days': (days.toList()..sort()),
        'from': from ?? '',
        'to': to ?? '',
        'allowed_departments': mode == authorizedOnly ? departments : const <String>[],
      };

  bool get allDay => from == null || to == null;
  bool get isValid =>
      name.trim().isNotEmpty &&
      days.isNotEmpty &&
      (allDay ? from == null && to == null : from != to);

  ZoneRule copyWith(
          {String? name,
          String? mode,
          String? label,
          Set<int>? days,
          String? from,
          String? to,
          List<String>? departments,
          bool clearTimes = false}) =>
      ZoneRule(
        name: name ?? this.name,
        mode: mode ?? this.mode,
        label: label ?? this.label,
        days: days ?? this.days,
        from: clearTimes ? null : (from ?? this.from),
        to: clearTimes ? null : (to ?? this.to),
        departments: departments ?? this.departments,
      );

  /// One line for lists: who is kept out and when.
  String get summary {
    final who = mode == authorizedOnly
        ? (departments.isEmpty
            ? 'Only authorized staff'
            : 'Only ${departments.join(', ')}')
        : 'Nobody';
    final d = days.length == 7
        ? 'every day'
        : (days.toList()..sort()).map((i) => weekdays[i]).join(', ');
    return '$who allowed · ${allDay ? 'all day' : '$from to $to'} · $d';
  }
}
