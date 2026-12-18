import '../../../../core/ui/adaptive_header.dart';
import '../../../../core/ui/app_dialog.dart';
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../domain/repositories/alert_repository.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/count_up.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../models/models.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/alert_inbox_cubit.dart';
import 'inbox_page.dart';
import '../widgets/clean_violations.dart';

enum _View { board, list }

/// Violations page: a kanban board (New, Acknowledged, Resolved, Dismissed) and the table view.
/// Dropping a card asks for the mandatory audit note, then commits after a short Undo window.
class ViolationsPage extends StatefulWidget {
  /// yyyy-MM-dd in the site's timezone: show only that day's violations (from the Reports page).
  final String? date;
  /// Test hook replacing the HTTP call that lists the ids of that day's violations.
  final Future<List<SurveillanceEvent>> Function(String siteId, String date)? dayLoader;
  const ViolationsPage({super.key, this.date, this.dayLoader});
  @override
  State<ViolationsPage> createState() => _ViolationsPageState();
}

class _ViolationsPageState extends State<ViolationsPage> {
  _View _view = _View.board;
  List<SurveillanceEvent>? _dayEvents;
  String? _dayError;
  String? _loadedFor;

  Future<void> _loadDay() async {
    final d = widget.date;
    final site = context.read<SiteCubit>().state;
    if (d == null || site is! SiteLoaded) return;
    final key = '${site.selectedSite.id}|$d';
    if (_loadedFor == key) return;
    _loadedFor = key;
    setState(() { _dayEvents = null; _dayError = null; });
    try {
      final ev = widget.dayLoader != null ? await widget.dayLoader!(site.selectedSite.id, d) : await sl<IAlertRepository>().getAlertsForDay(site.selectedSite.id, d);
      if (mounted && _loadedFor == key) setState(() => _dayEvents = ev);
    } catch (e) {
      if (mounted && _loadedFor == key) setState(() => _dayError = 'The violations of this day could not be loaded.');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _loadDay();
  }

  @override
  void didUpdateWidget(ViolationsPage old) {
    super.didUpdateWidget(old);
    if (old.date != widget.date) _loadDay();
  }

  @override
  Widget build(BuildContext context) {
    final day = widget.date;
    final ev = day == null ? null : (_dayEvents ?? const <SurveillanceEvent>[]);
    return BlocListener<AlertInboxCubit, AlertInboxState>(
      // After a move on the board the inbox reloads; reload the day too so the cards show the new state.
      listenWhen: (a, b) => day != null && b is AlertInboxLoaded && a is! AlertInboxLoaded,
      listener: (_, __) { _loadedFor = null; _loadDay(); },
      child: Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
        child: AdaptiveHeader(
          trailingWidth: isAdminUser(context) ? 320 : 200,
          lead: Text('Violations', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [const CleanViolationsButton(), if (isAdminUser(context)) const SizedBox(width: 10), Segmented<_View>(options: _View.values, selected: _view, label: (v) => v == _View.board ? 'Board' : 'List', icon: (v) => v == _View.board ? AppIcons.kanbanView : AppIcons.tableRows, onChanged: (v) => setState(() => _view = v))]),
        ),
      ),
      if (day != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
          child: Align(
            alignment: Alignment.centerLeft,
            child: InputChip(
              key: const Key('day-filter'),
              avatar: const Icon(AppIcons.event, size: 16),
              label: Text(_dayError ?? (_dayEvents == null ? 'Loading ${DateFormat('EEE d MMM').format(DateTime.parse(day))}…' : '${DateFormat('EEE d MMM').format(DateTime.parse(day))}: ${_dayEvents!.length} violation${_dayEvents!.length == 1 ? '' : 's'}')),
              onDeleted: () => context.go('/inbox'),
              deleteButtonTooltipMessage: 'Show all days',
            ),
          ),
        ),
      Expanded(child: AnimatedSwitcher(duration: AppMotion.base, reverseDuration: Duration.zero, child: _view == _View.board ? _Board(key: const ValueKey('board'), events: ev) : InboxPage(key: const ValueKey('list'), events: ev))),
    ]));
  }
}

class _Col {
  final String state, title, action;
  final IconData icon;
  const _Col(this.state, this.title, this.action, this.icon);
}

const _cols = <_Col>[
  _Col('NEW', 'New', '', AppIcons.inbox),
  _Col('ACKNOWLEDGED', 'Acknowledged', 'ACKNOWLEDGE', AppIcons.visibility),
  _Col('RESOLVED', 'Resolved', 'RESOLVE', AppIcons.success),
  _Col('DISMISSED', 'Dismissed', 'DISMISS', AppIcons.blocked),
];

bool _canMove(String from, String to) {
  from = _norm(from);
  if (from == to) return false;
  if (from == 'NEW') return to != 'NEW';
  if (from == 'ACKNOWLEDGED') return to == 'RESOLVED' || to == 'DISMISSED';
  return false;
}

String _norm(String s) {
  final u = s.toUpperCase();
  return u == 'FALSE_POSITIVE' ? 'DISMISSED' : u;
}

class _Pending {
  final SurveillanceEvent event;
  final String to, action, note, siteId;
  _Pending(this.event, this.to, this.action, this.note, this.siteId);
}

class _Board extends StatefulWidget {
  final List<SurveillanceEvent>? events;
  const _Board({super.key, this.events});
  @override
  State<_Board> createState() => _BoardState();
}

class _BoardState extends State<_Board> {
  final Map<String, _Pending> _pending = {};
  Timer? _timer;
  String? _hoverCol;

  @override
  void dispose() {
    _timer?.cancel();
    _commitAll();
    super.dispose();
  }

  Future<void> _commitAll() async {
    final items = _pending.values.toList();
    _pending.clear();
    for (final p in items) {
      try {
        await context.read<AlertInboxCubit>().executeAction(p.siteId, p.event.id, p.action, p.note);
      } catch (_) {}
    }
  }

  String _stateOf(SurveillanceEvent e) => _pending[e.id]?.to ?? _norm(e.state);

  Future<String?> _askNote(String title) {
    final c = TextEditingController();
    return showAppDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        final ok = c.text.trim().length >= 10;
        return AlertDialog(
          backgroundColor: AppColors.panel,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
          title: Text(title, style: AppTypography.titleLarge),
          content: SizedBox(
            width: 380,
            child: TextField(key: const Key('board-note'), controller: c, autofocus: true, maxLines: 3, onChanged: (_) => set(() {}), decoration: const InputDecoration(hintText: 'Audit note (at least 10 characters)')),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(key: const Key('board-note-ok'), onPressed: ok ? () => Navigator.pop(ctx, c.text.trim()) : null, child: const Text('Move')),
          ],
        );
      }),
    );
  }

  Future<void> _drop(SurveillanceEvent e, _Col to, String siteId) async {
    if (!_canMove(_stateOf(e), to.state)) {
      AppToast.show(context, 'A ${_stateOf(e).toLowerCase()} violation cannot move to ${to.title.toLowerCase()}', icon: AppIcons.info);
      return;
    }
    final note = await _askNote('Move to ${to.title}');
    if (note == null || !mounted) return;
    final p = _Pending(e, to.state, to.action, note, siteId);
    setState(() => _pending[e.id] = p);
    _timer?.cancel();
    AppToast.show(context, 'Moved to ${to.title}', actionLabel: 'Undo', duration: const Duration(seconds: 5), onAction: () {
      _timer?.cancel();
      setState(() => _pending.remove(e.id));
    });
    _timer = Timer(const Duration(seconds: 5), () async {
      if (!mounted) return;
      final cubit = context.read<AlertInboxCubit>();
      final items = _pending.values.toList();
      for (final it in items) {
        try {
          await cubit.executeAction(it.siteId, it.event.id, it.action, it.note);
          _pending.remove(it.event.id);
        } catch (_) {
          _pending.remove(it.event.id);
          if (mounted) AppToast.show(context, 'Could not move that violation. Check permissions and retry.', icon: AppIcons.error);
        }
      }
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final st = context.watch<AlertInboxCubit>().state;
    final site = context.watch<SiteCubit>().state;
    final siteId = site is SiteLoaded ? site.selectedSite.id : '';
    final all = st is AlertInboxLoaded ? st.alerts : st is AlertInboxDegradedOffline ? st.cachedAlerts : <SurveillanceEvent>[];
    final alerts = widget.events ?? all;
    if (st is AlertInboxLoading && alerts.isEmpty) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    if (st is AlertInboxError) return Center(child: Text(st.message, style: AppTypography.bodyMedium));

    return LayoutBuilder(builder: (context, box) {
      final narrow = box.maxWidth < AppBreakpoints.medium;
      final columns = [
        for (var i = 0; i < _cols.length; i++)
          Reveal(index: i, child: _column(_cols[i], alerts.where((e) => _stateOf(e) == _cols[i].state).toList()..sort((a, b) => b.occurredAt.compareTo(a.occurredAt)), siteId)),
      ];
      if (narrow) {
        return ListView.separated(padding: const EdgeInsets.fromLTRB(16, 0, 16, 90), itemCount: columns.length, separatorBuilder: (_, __) => const SizedBox(height: 14), itemBuilder: (_, i) => SizedBox(height: 420, child: columns[i]));
      }
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [for (var i = 0; i < columns.length; i++) ...[if (i > 0) const SizedBox(width: 16), Expanded(child: columns[i])]]),
      );
    });
  }

  Widget _column(_Col col, List<SurveillanceEvent> items, String siteId) {
    // Callers pass items newest-first; this builder does not sort or mutate.
    return DragTarget<SurveillanceEvent>(
      onWillAcceptWithDetails: (d) {
        final ok = _canMove(_stateOf(d.data), col.state);
        setState(() => _hoverCol = ok ? col.state : null);
        return ok;
      },
      onLeave: (_) => setState(() => _hoverCol = null),
      onAcceptWithDetails: (d) {
        setState(() => _hoverCol = null);
        _drop(d.data, col, siteId);
      },
      builder: (context, _, __) {
        final hot = _hoverCol == col.state;
        return AnimatedContainer(
          key: Key('col-${col.state}'),
          duration: AppMotion.base,
          curve: AppMotion.emphasized,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: hot ? AppColors.pillInactiveBg : AppColors.panel.withValues(alpha: 0.6), borderRadius: AppRadius.cardAll, border: Border.all(color: hot ? AppColors.ink : AppColors.borderStrong, width: hot ? 1.5 : 1)),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 12),
              child: Row(children: [
                Icon(col.icon, size: 16, color: AppColors.textSecondary),
                const SizedBox(width: 8),
                Expanded(child: Text(col.title, style: AppTypography.titleSmall)),
                Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2), decoration: BoxDecoration(color: AppColors.ink, borderRadius: AppRadius.pillAll), child: CountUp(value: items.length, style: AppTypography.labelLarge.copyWith(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.onInk))),
              ]),
            ),
            Expanded(
              child: items.isEmpty
                  ? Center(child: Text(col.state == 'NEW' ? 'Nothing to review' : 'Drop a violation here', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)))
                  : ListView.separated(padding: const EdgeInsets.only(right: 16), itemCount: items.length, separatorBuilder: (_, __) => const SizedBox(height: 10), itemBuilder: (_, i) => _card(items[i])),
            ),
          ]),
        );
      },
    );
  }

  Widget _card(SurveillanceEvent e) {
    final t = e.occurredAt.toLocal();
    final movable = _canMove(_stateOf(e), 'RESOLVED');
    final body = _CardBody(event: e, time: DateFormat('MMM d, HH:mm').format(t), onOpen: () => context.push('/alerts/${e.id}', extra: e), onDelete: isAdminUser(context) ? () => confirmAndDeleteViolation(context, e) : null);
    if (!movable) return body;
    return Draggable<SurveillanceEvent>(
      data: e,
      feedback: Material(color: AppColors.transparent, child: Transform.rotate(angle: 0.025, child: SizedBox(width: 300, child: _CardBody(event: e, time: DateFormat('MMM d, HH:mm').format(t), lifted: true, onOpen: () {})))),
      childWhenDragging: Opacity(opacity: 0.35, child: body),
      child: MouseRegion(cursor: SystemMouseCursors.grab, child: body),
    );
  }
}

class _CardBody extends StatelessWidget {
  final SurveillanceEvent event;
  final String time;
  final bool lifted;
  final VoidCallback onOpen;
  final VoidCallback? onDelete;
  const _CardBody({required this.event, required this.time, required this.onOpen, this.onDelete, this.lifted = false});

  @override
  Widget build(BuildContext context) {
    final label = event.label;
    return SoftCard(
      onTap: onOpen,
      radius: AppRadius.inner,
      padding: const EdgeInsets.all(14),
      color: AppColors.elevated,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(
              event.severity.toUpperCase().contains('1') || event.severity.toUpperCase() == 'CRITICAL'
                  ? AppIcons.priorityHigh // critical: filled mark, distinct shape
                  : AppIcons.circle, // lower severity: hollow ring
              size: 12,
              color: AppColors.ink),
          const SizedBox(width: 8),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.titleSmall)),
        ]),
        const SizedBox(height: 8),
        Text(event.cameraName ?? event.cameraId, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)),
        if (event.zoneName != null)
          Text(event.zoneName!, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: 10),
        Row(children: [
          Icon(AppIcons.scheduleRounded, size: 13, color: AppColors.textMuted),
          const SizedBox(width: 5),
          Text(time, style: AppTypography.labelSmall.copyWith(color: AppColors.textMuted)),
          const Spacer(),
          if (event.metadata['confidence_known'] == true) Text('${(event.confidence * 100).round()}%', style: AppTypography.labelSmall.copyWith(color: AppColors.textMuted)),
          if (onDelete != null) InkResponse(key: Key('delete-${event.id}'), onTap: onDelete, radius: 16, child: Padding(padding: const EdgeInsets.only(left: 10), child: Icon(AppIcons.delete, size: 16, color: AppColors.textMuted))),
        ]),
      ]),
    );
  }
}
