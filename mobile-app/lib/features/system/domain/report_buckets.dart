import 'package:intl/intl.dart';

enum ReportGroup { day, week, month }

/// One bar or point of the Reports charts: a day, a 7-day block or a calendar month.
class ReportBucket {
  final String label;
  final String full;
  final DateTime from;
  final DateTime to;
  final int count;
  const ReportBucket(this.label, this.full, this.from, this.to, this.count);
}

/// Number of days to ask the server for. Months run from the first day of the oldest month.
int reportDaysFor(ReportGroup g, int span, DateTime today) {
  switch (g) {
    case ReportGroup.day:
      return span;
    case ReportGroup.week:
      return span * 7;
    case ReportGroup.month:
      final first = DateTime(today.year, today.month - (span - 1), 1);
      return DateTime(today.year, today.month, today.day).difference(first).inDays + 1;
  }
}

DateTime _d(String iso) {
  final p = iso.split('-').map(int.parse).toList();
  return DateTime(p[0], p[1], p[2]);
}

/// Groups the server's per-day counts. Weeks are 7-day blocks ending on the last day returned.
List<ReportBucket> bucketDays(List<Map<String, dynamic>> days, ReportGroup g) {
  final f = DateFormat('d MMM');
  final out = <ReportBucket>[];
  if (days.isEmpty) return out;
  int c(Map<String, dynamic> m) => (m['count'] as num).toInt();
  switch (g) {
    case ReportGroup.day:
      for (final m in days) {
        final d = _d('${m['date']}');
        out.add(ReportBucket(DateFormat('d MMM').format(d), DateFormat('EEE d MMM').format(d), d, d, c(m)));
      }
    case ReportGroup.week:
      for (var i = 0; i + 7 <= days.length; i += 7) {
        final blk = days.sublist(i, i + 7);
        final a = _d('${blk.first['date']}'), b = _d('${blk.last['date']}');
        out.add(ReportBucket(f.format(a), '${f.format(a)} to ${f.format(b)}', a, b, blk.fold<int>(0, (s, m) => s + c(m))));
      }
    case ReportGroup.month:
      final byKey = <String, List<Map<String, dynamic>>>{};
      for (final m in days) {
        byKey.putIfAbsent('${m['date']}'.substring(0, 7), () => []).add(m);
      }
      for (final e in byKey.entries) {
        final a = _d('${e.value.first['date']}'), b = _d('${e.value.last['date']}');
        out.add(ReportBucket(DateFormat('MMM').format(a), DateFormat('MMMM yyyy').format(a), a, b, e.value.fold<int>(0, (s, m) => s + c(m))));
      }
  }
  return out;
}

/// Indexes of the buckets with the highest counts (up to [n]); buckets with no violations never rank.
Set<int> topBuckets(List<ReportBucket> b, {int n = 3}) {
  final idx = [for (var i = 0; i < b.length; i++) if (b[i].count > 0) i]..sort((x, y) => b[y].count.compareTo(b[x].count));
  return idx.take(n).toSet();
}
