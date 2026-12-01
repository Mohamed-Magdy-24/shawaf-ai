import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/ui/soft_card.dart';

typedef FeedbackSummaryLoader = Future<Map<String, dynamic>> Function(String siteId);

/// Per alarm type: how many alarms the operators judged and what share was right.
class FeedbackAccuracyCard extends StatefulWidget {
  final String? siteId;
  final FeedbackSummaryLoader? loader;
  const FeedbackAccuracyCard({super.key, required this.siteId, this.loader});

  @override
  State<FeedbackAccuracyCard> createState() => _FeedbackAccuracyCardState();
}

class _FeedbackAccuracyCardState extends State<FeedbackAccuracyCard> {
  List<Map> _rows = const [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant FeedbackAccuracyCard old) {
    super.didUpdateWidget(old);
    if (old.siteId != widget.siteId) _load();
  }

  Future<void> _load() async {
    final id = widget.siteId;
    if (id == null) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final res = widget.loader != null
          ? await widget.loader!(id)
          : Map<String, dynamic>.from(await sl<IApiClient>().get('/api/v1/sites/$id/feedback/summary') as Map);
      if (!mounted) return;
      setState(() {
        _rows = (res['types'] as List? ?? const []).whereType<Map>().toList();
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _loading = false;
        });
      }
    }
  }

  String _percent(Object? v) => v is num ? '${(v * 100).round()}%' : '-';

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final judged = _rows.where((r) => (r['reviewed'] ?? 0) is num && (r['reviewed'] as num) > 0).toList();
    return SoftCard(
      key: const ValueKey('feedback-accuracy-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Alarm accuracy from operator answers', style: text.titleMedium),
        const SizedBox(height: 4),
        Text('Share of judged alarms the operators marked correct. A dismissed alarm counts as wrong.', style: text.bodySmall),
        const SizedBox(height: 12),
        if (_loading)
          const Text('Loading')
        else if (_failed)
          const Text('Could not load the answers.')
        else if (judged.isEmpty)
          const Text('No alarm has been judged yet. Open an alarm and press Correct alarm or Wrong alarm.')
        else
          for (final r in judged)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Expanded(child: Text('${r['type']}')),
                Text('${_percent(r['accuracy'])} correct  (${r['correct']} of ${r['reviewed']}, ${r['total']} alarms)'),
              ]),
            ),
      ]),
    );
  }
}
