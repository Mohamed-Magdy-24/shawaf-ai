import 'dart:typed_data';
import '../../../../core/ui/reveal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/platform/clip_player.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../services/api_service.dart';

/// One incident: the person followed across cameras, with one combined clip.
/// Identity, when present, is a lead for a person to confirm.
class IncidentPage extends StatefulWidget {
  final String siteId, incidentId;
  const IncidentPage({super.key, required this.siteId, required this.incidentId});
  @override
  State<IncidentPage> createState() => _IncidentPageState();
}

class _IncidentPageState extends State<IncidentPage> {
  late Future<Map<String, dynamic>> _data = sl<ApiService>().getJourney(widget.siteId, widget.incidentId);
  late Future<List<int>?> _clip = sl<ApiService>().getJourneyClip(widget.siteId, widget.incidentId);

  void _reload() => setState(() {
        _data = sl<ApiService>().getJourney(widget.siteId, widget.incidentId);
        _clip = sl<ApiService>().getJourneyClip(widget.siteId, widget.incidentId);
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const Key('incident-page'),
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.canvas,
        elevation: 0,
        leading: BackButton(onPressed: () => context.canPop() ? context.pop() : context.go('/alerts')),
        title: Text('Incident', style: AppTypography.titleMedium),
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: _data,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError || snap.data == null) {
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text('This incident could not be loaded.', style: AppTypography.bodyMedium),
                const SizedBox(height: 10),
                OutlinedButton(onPressed: _reload, child: const Text('Try again')),
              ]),
            );
          }
          return _body(snap.data!);
        },
      ),
    );
  }

  DateTime? _t(dynamic v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
  String _fmt(DateTime? d) => d == null ? '-' : DateFormat('d MMM, HH:mm:ss').format(d);

  Widget _body(Map<String, dynamic> d) {
    final name = d['employee_name'] as String?;
    final score = (d['match_score'] as num?)?.toDouble();
    final journey = (d['journey'] as List? ?? const []).cast<Map<String, dynamic>>();
    final viol = (d['violations'] as List? ?? const []).cast<Map<String, dynamic>>();
    final reason = (d['end_reason'] as String?)?.replaceAll('_', ' ');
    final identified = name != null && name.isNotEmpty;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: Reveal.stagger([
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: AppColors.elevated, borderRadius: BorderRadius.circular(AppRadius.card), border: Border.all(color: AppColors.borderline)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(identified ? 'Possible match: $name' : 'Unidentified person', key: const Key('incident-title'), style: AppTypography.titleLarge),
            const SizedBox(height: 4),
            if (identified && score != null)
              Text('${d['department'] ?? ''} · confidence ${(score * 100).round()}%', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            const SizedBox(height: 8),
            Text(
              identified
                  ? 'This match is a lead for a person to confirm. It is not a final identification.'
                  : 'No face match was made. The person was followed by appearance only.',
              key: const Key('incident-lead-note'),
              style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 10),
            Text('${_fmt(_t(d['started_at']))} to ${_fmt(_t(d['ended_at']))}${reason == null ? '' : ' · ended: ${reason.toLowerCase()}'}',
                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
          ]),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 320,
          child: FutureBuilder<List<int>?>(
            future: _clip,
            builder: (context, s) {
              if (s.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
              final data = s.data;
              if (s.hasError || data == null) {
                return Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(s.hasError ? 'The clip could not be loaded.' : 'No combined clip was recorded for this incident.', style: AppTypography.bodyMedium),
                    const SizedBox(height: 8),
                    OutlinedButton(onPressed: _reload, child: const Text('Check again')),
                  ]),
                );
              }
              return buildClipPlayer(Uint8List.fromList(data), 'incident-${widget.incidentId}');
            },
          ),
        ),
        const SizedBox(height: 20),
        Text('Journey', style: AppTypography.titleSmall),
        const SizedBox(height: 8),
        if (journey.isEmpty)
          Text('No camera sightings recorded.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted))
        else
          for (final j in journey)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.videocam_outlined, size: 18, color: AppColors.textMuted),
              title: Text('${j['camera_name'] ?? j['camera_id']}', style: AppTypography.bodyMedium),
              subtitle: Text('${_fmt(_t(j['first_seen']))} to ${_fmt(_t(j['last_seen']))}', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            ),
        const SizedBox(height: 16),
        Text('Violations', style: AppTypography.titleSmall),
        const SizedBox(height: 8),
        if (viol.isEmpty)
          Text('No violations are linked to this incident.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted))
        else
          for (final v in viol)
            ListTile(
              key: Key('incident-violation-${v['id']}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.amber),
              title: Text('${v['type']}'.replaceAll('_', ' ').toLowerCase(), style: AppTypography.bodyMedium),
              subtitle: Text('${v['camera_id']} · ${_fmt(_t(v['created_at']))}', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
              onTap: () => context.push('/alerts/${v['id']}'),
            ),
      ]),
    );
  }
}
