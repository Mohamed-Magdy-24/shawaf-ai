import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/cameras/domain/zone_rule.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/domain/entities/infrastructure_snapshot.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/domain/entities/nvr_record.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/domain/entities/saved_zone.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/domain/repositories/infrastructure_repository.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/cubit/infrastructure_nvrs_cubit.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/cubit/infrastructure_sites_cubit.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/cubit/infrastructure_zones_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _FakeInfrastructureRepository implements IInfrastructureRepository {
  bool denySites = false;
  bool denyZones = false;
  bool denyNvrs = false;
  int sitesCalls = 0;
  int zonesCalls = 0;
  int nvrsCalls = 0;

  @override
  Future<InfrastructureSitesSnapshot> getSites() async {
    sitesCalls++;
    if (denySites) throw Exception('Sites unavailable');
    return const InfrastructureSitesSnapshot(sites: [
      Site(
        id: 'site-1',
        code: 'BNF',
        name: 'BNF Facility',
        timezone: 'Africa/Cairo',
        isActive: true,
      ),
      Site(
        id: 'site-2',
        code: 'RNF',
        name: 'RNF Facility',
        timezone: 'Africa/Cairo',
        isActive: false,
      ),
    ]);
  }

  @override
  Future<InfrastructureZonesSnapshot> getZones(String siteId) async {
    zonesCalls++;
    if (denyZones) throw Exception('Zones unavailable');
    return InfrastructureZonesSnapshot(siteId: siteId, zones: const [
      SavedZone(
        id: 'zone-1',
        cameraId: 'cam-01',
        cameraName: 'Gate 1',
        rule: ZoneRule(name: 'Yard'),
      ),
    ]);
  }

  @override
  Future<void> saveZoneRule(String siteId, String cameraId, ZoneRule rule) async {}

  @override
  Future<InfrastructureNvrsSnapshot> getNvrs(String siteId) async {
    nvrsCalls++;
    if (denyNvrs) throw Exception('Nvrs unavailable');
    return InfrastructureNvrsSnapshot(siteId: siteId, nvrs: const [
      NvrRecord(id: 'nvr-1', name: 'Main recorder', vendor: 'DAHUA', hostIp: '10.0.0.9'),
    ]);
  }

  @override
  Future<String> createNvr(
    String siteId, {
    required String name,
    required String vendor,
    required String host,
    required int port,
    required String username,
    required String password,
  }) async =>
      'nvr-1';

  @override
  Future<void> addCamera(
    String siteId, {
    required String cameraId,
    required String nvrId,
    required String name,
    required String rtspUrl,
  }) async {}

  @override
  Future<Map<String, dynamic>> testCameraConnection(String siteId, String rtspUrl) async => const {};

  @override
  Future<void> deleteNvr(String siteId, String nvrId) async {}
}

void main() {
  group('InfrastructureSitesCubit', () {
    test('load emits InfrastructureSitesLoaded with the server sites', () async {
      final cubit = InfrastructureSitesCubit(repository: _FakeInfrastructureRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<InfrastructureSitesInitial>());
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<InfrastructureSitesLoaded>());
      final snapshot = (state as InfrastructureSitesLoaded).snapshot;
      expect(snapshot.sites.length, 2);
      expect(snapshot.sites.first.code, 'BNF');
      expect(snapshot.sites.last.isActive, isFalse);
    });

    test('load failure emits InfrastructureSitesError with the repository message, as the legacy cubits surface it', () async {
      final cubit = InfrastructureSitesCubit(
          repository: _FakeInfrastructureRepository()..denySites = true);
      addTearDown(cubit.close);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<InfrastructureSitesError>());
      // Byte-identical to the legacy behaviour: SiteCubit, AlertInboxCubit
      // and CameraManagementCubit surface the thrown message with the
      // 'Exception: ' prefix stripped. The sites page never had error
      // copy of its own, so the cubit invents none.
      expect((state as InfrastructureSitesError).message, 'Sites unavailable');
    });

    test('refresh keeps the loaded snapshot visible while loading', () async {
      final cubit = InfrastructureSitesCubit(repository: _FakeInfrastructureRepository());
      addTearDown(cubit.close);
      await cubit.load();
      final pending = cubit.load();
      final loading = cubit.state;
      expect(loading, isA<InfrastructureSitesLoading>());
      expect((loading as InfrastructureSitesLoading).snapshot?.sites.length, 2);
      await pending;
      expect(cubit.state, isA<InfrastructureSitesLoaded>());
    });

    test('a failed load is not retried inside the cooldown, and a forced load retries it', () async {
      final repository = _FakeInfrastructureRepository()..denySites = true;
      final cubit = InfrastructureSitesCubit(repository: repository);
      addTearDown(cubit.close);
      await cubit.load();
      expect(cubit.state, isA<InfrastructureSitesError>());
      await cubit.load();
      expect(repository.sitesCalls, 1);
      repository.denySites = false;
      await cubit.load(force: true);
      expect(repository.sitesCalls, 2);
      expect(cubit.state, isA<InfrastructureSitesLoaded>());
    });
  });

  group('InfrastructureZonesCubit', () {
    test('load emits InfrastructureZonesLoaded with the site zones', () async {
      final cubit = InfrastructureZonesCubit(repository: _FakeInfrastructureRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<InfrastructureZonesInitial>());
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<InfrastructureZonesLoaded>());
      final snapshot = (state as InfrastructureZonesLoaded).snapshot;
      expect(snapshot.siteId, 'site-1');
      expect(snapshot.zones.length, 1);
      expect(snapshot.zones.first.rule.name, 'Yard');
      expect(snapshot.zones.first.cameraName, 'Gate 1');
    });

    test('load failure emits InfrastructureZonesError with the repository message, as the legacy cubits surface it', () async {
      final cubit = InfrastructureZonesCubit(
          repository: _FakeInfrastructureRepository()..denyZones = true);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<InfrastructureZonesError>());
      expect((state as InfrastructureZonesError).message, 'Zones unavailable');
    });

    test('refresh keeps the loaded snapshot visible while loading', () async {
      final cubit = InfrastructureZonesCubit(repository: _FakeInfrastructureRepository());
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final pending = cubit.load('site-1');
      final loading = cubit.state;
      expect(loading, isA<InfrastructureZonesLoading>());
      expect((loading as InfrastructureZonesLoading).snapshot?.zones.length, 1);
      await pending;
      expect(cubit.state, isA<InfrastructureZonesLoaded>());
    });

    test('a failed site is not retried inside the cooldown, a different site is tried at once, and a forced load retries it', () async {
      final repository = _FakeInfrastructureRepository()..denyZones = true;
      final cubit = InfrastructureZonesCubit(repository: repository);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      expect(cubit.state, isA<InfrastructureZonesError>());
      await cubit.load('site-1');
      expect(repository.zonesCalls, 1);
      repository.denyZones = false;
      await cubit.load('site-2');
      expect(repository.zonesCalls, 2);
      var state = cubit.state;
      expect(state, isA<InfrastructureZonesLoaded>());
      expect((state as InfrastructureZonesLoaded).snapshot.siteId, 'site-2');
      repository.denyZones = true;
      await cubit.load('site-1', force: true);
      expect(repository.zonesCalls, 3);
      expect(cubit.state, isA<InfrastructureZonesError>());
      repository.denyZones = false;
      await cubit.load('site-1', force: true);
      expect(cubit.state, isA<InfrastructureZonesLoaded>());
    });
  });

  group('InfrastructureNvrsCubit', () {
    test('load emits InfrastructureNvrsLoaded with the site recorders', () async {
      final cubit = InfrastructureNvrsCubit(repository: _FakeInfrastructureRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<InfrastructureNvrsInitial>());
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<InfrastructureNvrsLoaded>());
      final snapshot = (state as InfrastructureNvrsLoaded).snapshot;
      expect(snapshot.siteId, 'site-1');
      expect(snapshot.nvrs.length, 1);
      expect(snapshot.nvrs.first.name, 'Main recorder');
      expect(snapshot.nvrs.first.hostIp, '10.0.0.9');
    });

    test('load failure emits InfrastructureNvrsError with the repository message, as the legacy cubits surface it', () async {
      final cubit = InfrastructureNvrsCubit(
          repository: _FakeInfrastructureRepository()..denyNvrs = true);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<InfrastructureNvrsError>());
      expect((state as InfrastructureNvrsError).message, 'Nvrs unavailable');
    });

    test('refresh keeps the loaded snapshot visible while loading', () async {
      final cubit = InfrastructureNvrsCubit(repository: _FakeInfrastructureRepository());
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final pending = cubit.load('site-1');
      final loading = cubit.state;
      expect(loading, isA<InfrastructureNvrsLoading>());
      expect((loading as InfrastructureNvrsLoading).snapshot?.nvrs.length, 1);
      await pending;
      expect(cubit.state, isA<InfrastructureNvrsLoaded>());
    });

    test('a failed site is not retried inside the cooldown, and a forced load retries it', () async {
      final repository = _FakeInfrastructureRepository()..denyNvrs = true;
      final cubit = InfrastructureNvrsCubit(repository: repository);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      expect(cubit.state, isA<InfrastructureNvrsError>());
      await cubit.load('site-1');
      expect(repository.nvrsCalls, 1);
      repository.denyNvrs = false;
      await cubit.load('site-1', force: true);
      expect(repository.nvrsCalls, 2);
      expect(cubit.state, isA<InfrastructureNvrsLoaded>());
    });
  });
}
