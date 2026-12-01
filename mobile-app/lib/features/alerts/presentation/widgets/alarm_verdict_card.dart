import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';

/// The operator's verdict on an alarm: [verdict] is 'correct', 'wrong' or '' (none yet).
/// [source] is 'operator', or 'dismissed' when the alarm was dismissed as a false positive without a verdict.
class AlarmVerdict {
  final String verdict;
  final String source;
  const AlarmVerdict(this.verdict, this.source);
  factory AlarmVerdict.fromJson(Map<String, dynamic> j) => AlarmVerdict('${j['verdict'] ?? ''}', '${j['source'] ?? ''}');
}

typedef VerdictLoader = Future<AlarmVerdict> Function(String violationId);
typedef VerdictSaver = Future<AlarmVerdict> Function(String violationId, String verdict);

Future<AlarmVerdict> _defaultLoad(String id) async =>
    AlarmVerdict.fromJson(Map<String, dynamic>.from(await sl<IApiClient>().get('/api/v1/violations/$id/feedback') as Map));

Future<AlarmVerdict> _defaultSave(String id, String verdict) async => AlarmVerdict.fromJson(
    Map<String, dynamic>.from(await sl<IApiClient>().post('/api/v1/violations/$id/feedback', body: {'verdict': verdict}) as Map));

/// "Was this alarm right?" Two buttons. The answer is kept so the model can be retrained on the cases it got wrong.
class AlarmVerdictCard extends StatefulWidget {
  final String violationId;
  final VerdictLoader? loader;
  final VerdictSaver? saver;
  const AlarmVerdictCard({super.key, required this.violationId, this.loader, this.saver});

  @override
  State<AlarmVerdictCard> createState() => _AlarmVerdictCardState();
}

class _AlarmVerdictCardState extends State<AlarmVerdictCard> {
  AlarmVerdict _current = const AlarmVerdict('', '');
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final v = await (widget.loader ?? _defaultLoad)(widget.violationId);
      if (mounted) setState(() => _current = v);
    } catch (_) {
      // No verdict can be shown; the buttons still work.
    }
  }

  Future<void> _save(String verdict) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final v = await (widget.saver ?? _defaultSave)(widget.violationId, verdict);
      if (mounted) setState(() => _current = v);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save the answer. Check your connection and permissions, then retry.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _status {
    if (_current.verdict.isEmpty) return 'No answer yet';
    final word = _current.verdict == 'correct' ? 'Marked correct' : 'Marked wrong';
    return _current.source == 'dismissed' ? '$word (dismissed as a false alarm)' : word;
  }

  Widget _button(String key, String label, String verdict) {
    final selected = _current.verdict == verdict;
    return Expanded(
      child: OutlinedButton(
        key: Key(key),
        style: OutlinedButton.styleFrom(
          foregroundColor: selected ? AppColors.canvas : AppColors.textPrimary,
          backgroundColor: selected ? AppColors.textPrimary : AppColors.canvas,
          side: BorderSide(color: AppColors.borderline),
          padding: const EdgeInsets.symmetric(vertical: 11),
          shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
        ),
        onPressed: _busy ? null : () => _save(verdict),
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Was this alarm right?', style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textSecondary, fontSize: 10.5)),
        AppSpacing.vGap8,
        Text(_status, key: const Key('verdict-status'), style: AppTypography.bodyMedium),
        AppSpacing.vGap12,
        Row(children: [
          _button('verdict-correct', 'Correct alarm', 'correct'),
          AppSpacing.hGap8,
          _button('verdict-wrong', 'Wrong alarm', 'wrong'),
        ]),
        if (_error != null) ...[
          AppSpacing.vGap8,
          Text(_error!, key: const Key('verdict-error'), style: AppTypography.bodySmall),
        ],
      ]),
    );
  }
}
