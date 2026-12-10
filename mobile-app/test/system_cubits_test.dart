import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/errors/exceptions.dart';
import 'package:shawaf_ai_mobile/features/system/domain/audit_entry.dart';
import 'package:shawaf_ai_mobile/features/system/domain/entities/system_snapshots.dart';
import 'package:shawaf_ai_mobile/features/system/domain/repositories/audit_repository.dart';
import 'package:shawaf_ai_mobile/features/system/domain/repositories/diagnostics_repository.dart';
import 'package:shawaf_ai_mobile/features/system/domain/repositories/settings_repository.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/cubit/accounts_cubit.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/cubit/audit_cubit.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/cubit/diagnostics_cubit.dart';

class _FakeSettingsRepository implements ISettingsRepository {
  bool deny = false;
  bool forbidden = false;
  int accountsCalls = 0;

  @override
  Future<AccountsSnapshot> getAccounts() async {
    accountsCalls++;
    if (forbidden) throw const ForbiddenException('not the admin');
    if (deny) throw Exception('socket closed');
    return const AccountsSnapshot(accounts: [
      {'username': 'admin', 'is_admin': true, 'disabled': false},
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

AuditEntry _entry(int id) => AuditEntry(
      id: id,
      at: DateTime.utc(2026, 12, 7, 10, id),
      actorType: 'user',
      actorLabel: 'operator_sec',
      action: 'LOGIN_SUCCESS',
      resource: 'session',
      details: const {},
    );

class _FakeAuditRepository implements IAuditRepository {
  bool deny = false;
  int calls = 0;
  final List<({String? action, int beforeId})> asks = [];

  @override
  Future<AuditPage> getAuditPage(
      {String? action, int beforeId = 0, int limit = 50}) async {
    calls++;
    asks.add((action: action, beforeId: beforeId));
    if (deny) throw Exception('server said no');
    if (beforeId > 0) return AuditPage(entries: [_entry(1)], nextBeforeId: 0);
    return AuditPage(entries: [_entry(2)], nextBeforeId: 1);
  }
}

class _FakeDiagnosticsRepository implements IDiagnosticsRepository {
  bool deny = false;
  int calls = 0;

  @override
  Future<Map<String, dynamic>> getHealth() async {
    calls++;
    if (deny) throw StateError('health failed');
    return const {
      'status': 'SERVING',
      'components': {'postgres': 'UP'},
      'uptime_sec': 90061,
    };
  }
}

void main() {
  group('AccountsCubit', () {
    test('load emits the accounts the repository returns', () async {
      final repo = _FakeSettingsRepository();
      final cubit = AccountsCubit(repository: repo);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<AccountsLoaded>());
      expect((state as AccountsLoaded).snapshot.accounts.single['username'],
          'admin');
      expect(repo.accountsCalls, 1);
    });

    test('a failure shows the connection sentence', () async {
      final repo = _FakeSettingsRepository()..deny = true;
      final cubit = AccountsCubit(repository: repo);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<AccountsError>());
      expect((state as AccountsError).message,
          'Cannot load accounts. Check the server and try again.');
    });

    test('a refusal shows the IT admin sentence', () async {
      final repo = _FakeSettingsRepository()..forbidden = true;
      final cubit = AccountsCubit(repository: repo);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<AccountsError>());
      expect((state as AccountsError).message,
          'Only the IT admin can manage accounts.');
    });

    test('a refresh keeps the loaded accounts while it loads', () async {
      final repo = _FakeSettingsRepository();
      final cubit = AccountsCubit(repository: repo);
      await cubit.load();
      final states = <AccountsState>[];
      final sub = cubit.stream.listen(states.add);
      await cubit.load();
      await sub.cancel();
      final loading = states.whereType<AccountsLoading>().single;
      expect(loading.snapshot?.accounts.single['username'], 'admin');
      expect(cubit.state, isA<AccountsLoaded>());
    });

    test('a failed load is not retried inside the cooldown, force retries',
        () async {
      final repo = _FakeSettingsRepository()..deny = true;
      final cubit = AccountsCubit(repository: repo);
      await cubit.load();
      await cubit.load();
      expect(repo.accountsCalls, 1);
      await cubit.load(force: true);
      expect(repo.accountsCalls, 2);
    });
  });

  group('AuditCubit', () {
    test('load emits the first page and its cursor', () async {
      final repo = _FakeAuditRepository();
      final cubit = AuditCubit(repository: repo);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<AuditLoaded>());
      final snapshot = (state as AuditLoaded).snapshot;
      expect(snapshot.action, isNull);
      expect(snapshot.entries.single.id, 2);
      expect(snapshot.nextBeforeId, 1);
    });

    test('loadOlder appends the next page from the cursor', () async {
      final repo = _FakeAuditRepository();
      final cubit = AuditCubit(repository: repo);
      await cubit.load();
      await cubit.loadOlder();
      final snapshot = (cubit.state as AuditLoaded).snapshot;
      expect(snapshot.entries.map((e) => e.id), [2, 1]);
      expect(snapshot.nextBeforeId, 0);
      expect(repo.asks.last.beforeId, 1);
    });

    test('a failure carries the repository message, stripped', () async {
      final repo = _FakeAuditRepository()..deny = true;
      final cubit = AuditCubit(repository: repo);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<AuditError>());
      expect((state as AuditError).message, 'server said no');
    });

    test('a failed filter is not retried inside the cooldown, force retries',
        () async {
      final repo = _FakeAuditRepository()..deny = true;
      final cubit = AuditCubit(repository: repo);
      await cubit.load();
      await cubit.load();
      expect(repo.calls, 1);
      await cubit.load(force: true);
      expect(repo.calls, 2);
    });

    test('a different filter is tried at once and drops the carried snapshot',
        () async {
      final repo = _FakeAuditRepository();
      final cubit = AuditCubit(repository: repo);
      await cubit.load();
      repo.deny = true;
      await cubit.load(action: 'LOGIN_FAILURE', force: true);
      expect(cubit.state, isA<AuditError>());
      repo.deny = false;
      final states = <AuditState>[];
      final sub = cubit.stream.listen(states.add);
      await cubit.load(action: 'LOGOUT');
      await sub.cancel();
      expect(repo.asks.last.action, 'LOGOUT');
      final loading = states.whereType<AuditLoading>().single;
      expect(loading.snapshot, isNull);
      final snapshot = (cubit.state as AuditLoaded).snapshot;
      expect(snapshot.action, 'LOGOUT');
    });
  });

  group('DiagnosticsCubit', () {
    test('load emits the health document', () async {
      final repo = _FakeDiagnosticsRepository();
      final cubit = DiagnosticsCubit(repository: repo);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<DiagnosticsLoaded>());
      expect((state as DiagnosticsLoaded).snapshot.health['status'],
          'SERVING');
    });

    test('a failure carries the stripped message', () async {
      final repo = _FakeDiagnosticsRepository()..deny = true;
      final cubit = DiagnosticsCubit(repository: repo);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<DiagnosticsError>());
      expect((state as DiagnosticsError).message, 'Bad state: health failed');
    });

    test('a failed load is not retried inside the cooldown, force retries',
        () async {
      final repo = _FakeDiagnosticsRepository()..deny = true;
      final cubit = DiagnosticsCubit(repository: repo);
      await cubit.load();
      await cubit.load();
      expect(repo.calls, 1);
      await cubit.load(force: true);
      expect(repo.calls, 2);
    });
  });
}
