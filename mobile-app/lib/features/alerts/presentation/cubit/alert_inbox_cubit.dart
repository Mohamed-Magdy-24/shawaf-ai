import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../models/models.dart';
import '../../domain/repositories/alert_repository.dart';
import 'alert_inbox_state.dart';

export 'alert_inbox_state.dart';

class AlertInboxCubit extends Cubit<AlertInboxState> {
  final IAlertRepository _repository;
  List<SurveillanceEvent> _cache = [];

  final StreamController<List<SurveillanceEvent>> _newAlerts = StreamController.broadcast();
  Set<String> _known = {};
  final StreamController<List<SurveillanceEvent>> _identified = StreamController.broadcast();
  Set<String> _identifiedIds = {};
  bool _seeded = false;
  bool _refreshing = false;
  String? _siteId;

  /// Bumped by every change the user makes (action, delete, reload). A background poll that started
  /// before the change holds the old list, so its answer is dropped instead of undoing the change.
  int _epoch = 0;

  /// Violations whose person became known since the last refresh (the follow-up after recording stops).
  Stream<List<SurveillanceEvent>> get identifiedAlerts => _identified.stream;

  static bool _isIdentified(SurveillanceEvent e) => (e.employeeId ?? '').isNotEmpty;

  /// Violations that appeared since the last load or refresh (state NEW only).
  Stream<List<SurveillanceEvent>> get newAlerts => _newAlerts.stream;

  AlertInboxCubit({required IAlertRepository repository})
      : _repository = repository,
        super(const AlertInboxInitial());

  Future<void> loadAlerts(String siteId) async {
    _epoch++;
    final epoch = _epoch;
    if (_siteId != siteId) {
      _cache = [];
      _siteId = siteId;
    }
    // A reload of the same site keeps showing the list, so the counters do not blink to zero.
    if (_cache.isEmpty) emit(const AlertInboxLoading());
    try {
      final alerts = await _repository.getAlertsInbox(siteId);
      if (epoch != _epoch) return;
      _cache = alerts;
      _known = alerts.map((e) => e.id).toSet();
      _identifiedIds = alerts.where(_isIdentified).map((e) => e.id).toSet();
      _seeded = true;
      if (alerts.isEmpty) {
        emit(const AlertInboxEmpty());
      } else {
        emit(AlertInboxLoaded(alerts));
      }
    } catch (e) {
      final errorMsg = e.toString().replaceAll('Exception: ', '');
      if (_cache.isNotEmpty) {
        emit(AlertInboxDegradedOffline(cachedAlerts: _cache, error: errorMsg));
      } else {
        emit(AlertInboxError(errorMsg));
      }
    }
  }

  /// Background refresh used by the live poller: no loading spinner, errors keep the last data.
  /// Emits only when something changed, and reports violations that are new.
  Future<void> refreshSilently(String siteId) async {
    if (!_seeded) {
      await loadAlerts(siteId);
      return;
    }
    if (_refreshing || isClosed) return;
    _refreshing = true;
    final epoch = _epoch;
    try {
      final alerts = await _repository.getAlertsInbox(siteId);
      if (isClosed || epoch != _epoch) return;
      final fresh = alerts.where((e) => !_known.contains(e.id)).toList();
      final changed = fresh.isNotEmpty ||
          alerts.length != _cache.length ||
          _signature(alerts) != _signature(_cache);
      final nowIdentified = alerts.where(_isIdentified).toList();
      final newlyIdentified = nowIdentified.where((e) => !_identifiedIds.contains(e.id)).toList();
      _identifiedIds = {..._identifiedIds, ...nowIdentified.map((e) => e.id)};
      _known = {..._known, ...alerts.map((e) => e.id)};
      _cache = alerts;
      if (newlyIdentified.isNotEmpty && !_identified.isClosed) _identified.add(newlyIdentified);
      if (changed) {
        emit(alerts.isEmpty ? const AlertInboxEmpty() : AlertInboxLoaded(alerts));
      } else if (state is AlertInboxDegradedOffline) {
        // The poll answers again, so the inbox is no longer degraded.
        emit(alerts.isEmpty ? const AlertInboxEmpty() : AlertInboxLoaded(alerts));
      }
      final news = fresh.where((e) => e.state.toUpperCase() == 'NEW').toList();
      if (news.isNotEmpty && !_newAlerts.isClosed) _newAlerts.add(news);
    } catch (e) {
      // Keep showing the last good data — but say that it is stale: a
      // failed poll moves a loaded inbox to its degraded state once
      // instead of leaving old data on screen dressed as fresh.
      // loadAlerts remains the path that reports a failure when there
      // is no cache to fall back on.
      if (_cache.isNotEmpty && state is AlertInboxLoaded) {
        emit(AlertInboxDegradedOffline(
          cachedAlerts: _cache,
          error: e.toString().replaceAll('Exception: ', ''),
        ));
      }
    } finally {
      _refreshing = false;
    }
  }

  String _signature(List<SurveillanceEvent> l) => l.map((e) => '${e.id}:${e.state}').join(',');

  @override
  Future<void> close() {
    _newAlerts.close();
    _identified.close();
    return super.close();
  }

  /// Drops violations that were deleted on the server, at once, so every counter falls in the same frame.
  void removeLocally(Iterable<String> ids) {
    final gone = ids.toSet();
    _epoch++;
    _cache = _cache.where((e) => !gone.contains(e.id)).toList();
    _known = _known.difference(gone);
    emit(_cache.isEmpty ? const AlertInboxEmpty() : AlertInboxLoaded(_cache));
  }

  void onRealtimeEventReceived(SurveillanceEvent event) {
    _cache = [event, ..._cache.where((e) => e.id != event.id)];
    emit(AlertInboxLoaded(_cache));
  }

  Future<bool> executeAction(
    String siteId,
    String eventId,
    String action,
    String note,
  ) async {
    try {
      final success = await _repository.executeAlertAction(siteId, eventId, action, note);
      if (success) {
        var finalState = action.toUpperCase();
        if (finalState == 'ACKNOWLEDGE' || finalState == 'ESCALATE') finalState = 'ACKNOWLEDGED';
        if (finalState == 'RESOLVE') finalState = 'RESOLVED';
        if (finalState == 'DISMISS') finalState = 'DISMISSED';
        // Only update after the repository validates the server's persisted response.
        _epoch++;
        _cache = _cache.map((event) => event.id == eventId
            ? event.copyWith(state: finalState) : event).toList();
        emit(AlertInboxLoaded(_cache));
        return true;
      }
      return false;
    } catch (e) {
      rethrow;
    }
  }
}
