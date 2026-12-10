import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/error_message.dart';

import '../../domain/entities/door.dart';
import '../../domain/entities/floor_map_data.dart';
import '../../domain/entities/zone.dart';
import '../../domain/repositories/zones_repository.dart';
import 'zones_state.dart';

export 'zones_state.dart';

class ZonesCubit extends Cubit<ZonesState> {
  final IZonesRepository _repository;

  ZonesCubit({required IZonesRepository repository})
      : _repository = repository,
        super(const ZonesInitial());

  FloorMapData? get _currentData {
    final s = state;
    if (s is ZonesLoaded) return s.data;
    if (s is ZonesLoading) return s.data;
    return null;
  }

  Future<void> load(String siteId) async {
    final current = _currentData;
    emit(ZonesLoading(data: current?.siteId == siteId ? current : null));
    try {
      final zones = await _repository.getZones(siteId);
      final doors = await _repository.getDoors(siteId);
      final calibrations = await _repository.getCalibrationStatuses(siteId);
      emit(ZonesLoaded(FloorMapData(
        siteId: siteId,
        zones: zones,
        doors: doors,
        calibrations: calibrations,
      )));
    } catch (_) {
      emit(const ZonesError(
          'تعذّر تحميل خريطة المناطق والأبواب من الخادم. قد تكون خدمة المناطق v2 غير مفعّلة على الخادم بعد — تحقّق من الاتصال وحاول مرة أخرى.'));
    }
  }

  /// Creates or updates a zone. Returns null on success, or the message to
  /// show the operator (the SiteCubit form pattern).
  Future<String?> saveZone(Zone zone, {required bool isNew}) async {
    final data = _currentData;
    if (data == null) return 'خريطة الموقع غير محمّلة بعد.';
    try {
      final saved = isNew
          ? await _repository.createZone(data.siteId, zone)
          : await _repository.updateZone(data.siteId, zone);
      emit(ZonesLoaded(data.copyWith(zones: [
        for (final z in data.zones)
          if (z.id != saved.id) z,
        saved,
      ])));
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  Future<String?> deleteZone(String zoneId) async {
    final data = _currentData;
    if (data == null) return 'خريطة الموقع غير محمّلة بعد.';
    try {
      await _repository.deleteZone(data.siteId, zoneId);
      emit(ZonesLoaded(data.copyWith(zones: [
        for (final z in data.zones)
          if (z.id != zoneId) z,
      ])));
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  Future<String?> saveDoor(Door door, {required bool isNew}) async {
    final data = _currentData;
    if (data == null) return 'خريطة الموقع غير محمّلة بعد.';
    try {
      final saved = isNew
          ? await _repository.createDoor(data.siteId, door)
          : await _repository.updateDoor(data.siteId, door);
      emit(ZonesLoaded(data.copyWith(doors: [
        for (final d in data.doors)
          if (d.id != saved.id) d,
        saved,
      ])));
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  Future<String?> deleteDoor(String doorId) async {
    final data = _currentData;
    if (data == null) return 'خريطة الموقع غير محمّلة بعد.';
    try {
      await _repository.deleteDoor(data.siteId, doorId);
      emit(ZonesLoaded(data.copyWith(doors: [
        for (final d in data.doors)
          if (d.id != doorId) d,
      ])));
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  String _message(Object e) => errorMessage(e);
}
