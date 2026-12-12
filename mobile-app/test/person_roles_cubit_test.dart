import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_role.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/role_matrix_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/roles_cubit.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/camera_calibration.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/door.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/zone.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/repositories/zones_repository.dart';

import 'person_roles_fake_repository.dart';

/// Shared with the widget tests.
typedef FakeZonesRepositoryForWidgets = FakeZonesRepository;

class FakeZonesRepository implements IZonesRepository {
  final FakeZonesListRepository inner = FakeZonesListRepository();

  @override
  Future<List<Zone>> getZones(String siteId) async {
    if (inner.deny) throw Exception('offline');
    return inner.zones;
  }

  @override
  Future<Zone> createZone(String siteId, Zone zone) =>
      throw UnimplementedError();
  @override
  Future<Zone> updateZone(String siteId, Zone zone) =>
      throw UnimplementedError();
  @override
  Future<void> deleteZone(String siteId, String zoneId) =>
      throw UnimplementedError();
  @override
  Future<List<Door>> getDoors(String siteId) => throw UnimplementedError();
  @override
  Future<Door> createDoor(String siteId, Door door) =>
      throw UnimplementedError();
  @override
  Future<Door> updateDoor(String siteId, Door door) =>
      throw UnimplementedError();
  @override
  Future<void> deleteDoor(String siteId, String doorId) =>
      throw UnimplementedError();
  @override
  Future<List<CameraCalibrationStatus>> getCalibrationStatuses(String siteId) =>
      throw UnimplementedError();
  @override
  Future<CameraCalibration> getCalibration(String siteId, String cameraId) =>
      throw UnimplementedError();
  @override
  Future<CameraCalibration> saveCalibration(
          String siteId, String cameraId, List<CalibrationPoint> points) =>
      throw UnimplementedError();
}

void main() {
  group('RolesCubit', () {
    test('load serves roles, settings and the shadow preview', () async {
      final cubit = RolesCubit(repository: FakePersonRoleRepository());
      addTearDown(cubit.close);
      await cubit.load('s1');
      final state = cubit.state as RolesLoaded;
      expect(
          state.roles.map((r) => r.name), ['Worker', 'Management', 'Visitor']);
      expect(state.settings.mode, RoleMode.shadow);
      expect(state.shadow?.totalWouldViolate, 6);
      expect(state.shadowError, isNull);
    });

    test('a shadow failure is honest but never blocks the roles', () async {
      final repo = FakePersonRoleRepository()..shadowDeny = true;
      final cubit = RolesCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      final state = cubit.state as RolesLoaded;
      expect(state.roles, isNotEmpty);
      expect(state.shadow, isNull);
      expect(state.shadowError, isNotNull);
    });

    test('load failure is an error state, not an empty list', () async {
      final repo = FakePersonRoleRepository()..deny = true;
      final cubit = RolesCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(cubit.state, isA<RolesError>());
    });

    test('create, update and delete keep the loaded list current', () async {
      final repo = FakePersonRoleRepository();
      final cubit = RolesCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');

      final created = await cubit.createRole(
        's1',
        name: 'Line 2 operator',
        defaultAccess: RoleAccess.denied,
        defaultMaskRequired: true,
        defaultHairnetRequired: true,
      );
      expect(created, isNull);
      var state = cubit.state as RolesLoaded;
      expect(state.roles.map((r) => r.name), contains('Line 2 operator'));

      final id = state.roles.firstWhere((r) => r.name == 'Line 2 operator').id;
      final updated = await cubit.updateRole(
        's1',
        id,
        name: 'Line 2 crew',
        defaultAccess: RoleAccess.allowed,
        defaultMaskRequired: false,
        defaultHairnetRequired: true,
        dwellLimitMin: 45,
      );
      expect(updated, isNull);
      state = cubit.state as RolesLoaded;
      final renamed = state.roles.firstWhere((r) => r.id == id);
      expect(renamed.name, 'Line 2 crew');
      expect(renamed.dwellLimitMin, 45);

      expect(await cubit.deleteRole('s1', id), isNull);
      state = cubit.state as RolesLoaded;
      expect(state.roles.map((r) => r.id), isNot(contains(id)));
    });

    test('a refused mutation returns the server message', () async {
      final repo = FakePersonRoleRepository();
      final cubit = RolesCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      repo.deny = true;
      final message = await cubit.deleteRole('s1', 'r-worker');
      expect(message, isNotNull);
      expect(message, contains('cannot be deleted'));
    });

    test('setMode preserves the visitor role and severity overrides', () async {
      final repo = FakePersonRoleRepository();
      final cubit = RolesCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(await cubit.setMode('s1', RoleMode.enforce), isNull);
      // The server clears both fields when they are omitted from the
      // settings PUT, so a mode change must send them back.
      expect(repo.lastSettingsWrite?.mode, RoleMode.enforce);
      expect(repo.lastSettingsWrite?.visitorRoleId, 'r-visitor');
      expect(
          repo.lastSettingsWrite?.severity, {'restricted_entry': 'critical'});
      final state = cubit.state as RolesLoaded;
      expect(state.settings.mode, RoleMode.enforce);
      expect(state.settings.visitorRoleId, 'r-visitor');
    });

    test('saveVisitorAndSeverity preserves the mode', () async {
      final repo = FakePersonRoleRepository();
      final cubit = RolesCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(
        await cubit.saveVisitorAndSeverity(
          's1',
          visitorRoleId: null,
          severityByZoneType: const {'ppe_required': 'critical'},
        ),
        isNull,
      );
      // The wholesale-replace PUT must carry the current mode back, or
      // editing severity would silently switch enforcement off.
      expect(repo.lastSettingsWrite?.mode, RoleMode.shadow);
      expect(repo.lastSettingsWrite?.visitorRoleId, isNull);
      expect(repo.lastSettingsWrite?.severity, {'ppe_required': 'critical'});
      final state = cubit.state as RolesLoaded;
      expect(state.settings.mode, RoleMode.shadow);
      expect(state.settings.visitorRoleId, isNull);
      expect(state.settings.severityFor(ZoneType.ppeRequired),
          AlertSeverity.critical);
      // Unpinned zone types resolve to the backend seed.
      expect(state.settings.severityFor(ZoneType.restrictedEntry),
          AlertSeverity.critical);
      expect(state.settings.severityFor(ZoneType.smokingAllowed),
          AlertSeverity.routine);
    });
  });

  group('resolveRoleRule precedence', () {
    final worker = role('r-worker');
    const zone = Zone(
      id: 'z-line',
      name: 'Line 1',
      type: ZoneType.ppeRequired,
      polygon: [],
    );

    test('role default applies when no cell is set', () {
      final eff = resolveRoleRule(role: worker, rules: const [], zone: zone);
      expect(eff.access, RoleAccess.denied);
      expect(eff.maskRequired, isTrue);
      expect(eff.hairnetRequired, isTrue);
    });

    test('zone-type cell beats the default, per dimension', () {
      final eff = resolveRoleRule(
        role: worker,
        rules: const [
          RoleZoneRule(
              zoneType: ZoneType.ppeRequired, access: RoleAccess.allowed),
        ],
        zone: zone,
      );
      expect(eff.access, RoleAccess.allowed);
      // Mask was not set on the cell: the role default still applies.
      expect(eff.maskRequired, isTrue);
    });

    test('specific-zone cell beats the zone-type cell', () {
      final eff = resolveRoleRule(
        role: worker,
        rules: const [
          RoleZoneRule(
              zoneType: ZoneType.ppeRequired, access: RoleAccess.allowed),
          RoleZoneRule(
              zoneId: 'z-line', access: RoleAccess.denied, maskRequired: false),
        ],
        zone: zone,
      );
      expect(eff.access, RoleAccess.denied);
      expect(eff.maskRequired, isFalse);
      expect(eff.hairnetRequired, isTrue);
    });
  });

  group('RoleMatrixCubit', () {
    test('load, edit a cell, save the whole matrix', () async {
      final repo = FakePersonRoleRepository();
      final cubit = RoleMatrixCubit(
        repository: repo,
        zonesRepository: FakeZonesRepository(),
      );
      addTearDown(cubit.close);
      await cubit.load('s1', role('r-worker'));
      var state = cubit.state as RoleMatrixLoaded;
      expect(state.zones.map((z) => z.id), ['z-line', 'z-store']);
      expect(state.dirty, isFalse);

      cubit.updateRule(const RoleZoneRule(
        zoneType: ZoneType.ppeRequired,
        access: RoleAccess.allowed,
      ));
      state = cubit.state as RoleMatrixLoaded;
      expect(state.dirty, isTrue);
      expect(state.effectiveForType(ZoneType.ppeRequired).access,
          RoleAccess.allowed);

      expect(await cubit.save(), isNull);
      state = cubit.state as RoleMatrixLoaded;
      expect(state.dirty, isFalse);
      expect(repo.lastRulesWrite, hasLength(1));
    });

    test('clearing every dimension removes the cell (inherit)', () async {
      final repo = FakePersonRoleRepository()
        ..rules = const [
          RoleZoneRule(
              zoneType: ZoneType.ppeRequired, access: RoleAccess.allowed),
        ];
      final cubit = RoleMatrixCubit(
        repository: repo,
        zonesRepository: FakeZonesRepository(),
      );
      addTearDown(cubit.close);
      await cubit.load('s1', role('r-worker'));
      final loaded = cubit.state as RoleMatrixLoaded;
      final cell = loaded.ruleForType(ZoneType.ppeRequired)!;
      cubit.updateRule(cell.copyWith(clearAccess: true));
      final state = cubit.state as RoleMatrixLoaded;
      expect(state.ruleForType(ZoneType.ppeRequired), isNull);
      expect(state.effectiveForType(ZoneType.ppeRequired).access,
          RoleAccess.denied);
    });

    test('zones failure keeps type rules editable with an honest error',
        () async {
      final zones = FakeZonesRepository()..inner.deny = true;
      final cubit = RoleMatrixCubit(
        repository: FakePersonRoleRepository(),
        zonesRepository: zones,
      );
      addTearDown(cubit.close);
      await cubit.load('s1', role('r-worker'));
      final state = cubit.state as RoleMatrixLoaded;
      expect(state.zones, isEmpty);
      expect(state.zonesError, isNotNull);
    });

    test('save failure keeps the edits and surfaces the message', () async {
      final repo = FakePersonRoleRepository();
      final cubit = RoleMatrixCubit(
        repository: repo,
        zonesRepository: FakeZonesRepository(),
      );
      addTearDown(cubit.close);
      await cubit.load('s1', role('r-worker'));
      cubit.updateRule(const RoleZoneRule(
        zoneId: 'z-store',
        access: RoleAccess.allowed,
      ));
      repo.deny = true;
      final message = await cubit.save();
      expect(message, isNotNull);
      final state = cubit.state as RoleMatrixLoaded;
      expect(state.dirty, isTrue);
      expect(state.saveError, isNotNull);
    });
  });
}
