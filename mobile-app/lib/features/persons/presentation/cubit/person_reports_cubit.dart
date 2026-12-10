import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/person_repository.dart';
import 'person_error_message.dart';
import 'person_reports_state.dart';

export 'person_reports_state.dart';

/// The outcome of an Excel export: the file bytes on success, or the
/// message to show.
typedef ReportExportOutcome = ({Uint8List? bytes, String? error});

/// The monthly per-person violation report for one site. The selected
/// month is a `yyyy-MM` string, the same shape the endpoint takes.
class PersonReportsCubit extends Cubit<PersonReportsState> {
  final IPersonRepository _repository;

  PersonReportsCubit({required IPersonRepository repository})
      : _repository = repository,
        super(const PersonReportsInitial());

  /// The month the screen opens on: the current calendar month.
  static String currentMonth() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
  }

  /// The month [delta] months away from [month] (`yyyy-MM`).
  static String shiftMonth(String month, int delta) {
    final parts = month.split('-');
    final year = int.tryParse(parts.elementAtOrNull(0) ?? '') ?? DateTime.now().year;
    final mon = int.tryParse(parts.elementAtOrNull(1) ?? '') ?? 1;
    final shifted = DateTime(year, mon + delta);
    return '${shifted.year.toString().padLeft(4, '0')}-${shifted.month.toString().padLeft(2, '0')}';
  }

  Future<void> load(String siteId, String month) async {
    final current = state;
    emit(PersonReportsLoading(
        report: current is PersonReportsLoaded ? current.report : null));
    try {
      final report = await _repository.getMonthlyReport(siteId, month);
      emit(PersonReportsLoaded(report));
    } catch (_) {
      emit(const PersonReportsError(
          'The monthly report could not be loaded. Check the connection and try again.'));
    }
  }

  /// Downloads the .xlsx for the loaded report's month. The page saves
  /// the bytes through the platform export path, like every other export
  /// in the app.
  Future<ReportExportOutcome> export(String siteId) async {
    final current = state;
    if (current is! PersonReportsLoaded) {
      return (bytes: null, error: 'The report is not loaded yet.');
    }
    emit(PersonReportsLoaded(current.report, exporting: true));
    try {
      final bytes = await _repository.exportMonthlyReport(siteId, current.report.month);
      emit(PersonReportsLoaded(current.report));
      return (bytes: bytes, error: null);
    } catch (e) {
      emit(PersonReportsLoaded(current.report));
      return (bytes: null, error: personErrorMessage(e));
    }
  }
}
