import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/persons/data/repositories/person_role_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_role.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/zone.dart';

/// Records calls and answers from a script keyed by "METHOD endpoint",
/// the same fake shape as person_repository_test.dart.
class _FakeApiClient implements IApiClient {
  final Map<String, dynamic> answers = {};
  final List<
      ({
        String method,
        String endpoint,
        Map<String, String>? query,
        dynamic body
      })> calls = [];

  dynamic _answer(String method, String endpoint,
      {Map<String, String>? query, dynamic body}) {
    calls.add((method: method, endpoint: endpoint, query: query, body: body));
    final key = '$method $endpoint';
    if (!answers.containsKey(key)) {
      throw Exception('no scripted answer for $key');
    }
    return answers[key];
  }

  @override
  Future<dynamic> getRaw(String endpoint,
          {Map<String, String>? queryParams}) async =>
      _answer('GET', endpoint, query: queryParams);
  @override
  Future<dynamic> get(String endpoint,
          {Map<String, String>? queryParams}) async =>
      _answer('GET', endpoint, query: queryParams);
  @override
  Future<dynamic> post(String endpoint, {dynamic body}) async =>
      _answer('POST', endpoint, body: body);
  @override
  Future<dynamic> put(String endpoint, {dynamic body}) async =>
      _answer('PUT', endpoint, body: body);
  @override
  Future<dynamic> patch(String endpoint, {dynamic body}) async =>
      _answer('PATCH', endpoint, body: body);
  @override
  Future<dynamic> delete(String endpoint) async => _answer('DELETE', endpoint);
  @override
  void setAuthToken(String? token) {}
  @override
  String? get authToken => 'session';
  @override
  void setRefreshToken(String? token) {}
  @override
  String? get refreshToken => null;
  @override
  Future<bool> refreshAuthToken() async => false;
}

Map<String, dynamic> _roleJson(String id, String name) => {
      'id': id,
      'site_id': 's1',
      'name': name,
      'description': '',
      'is_system': true,
      'default_access': 'denied',
      'default_mask_required': true,
      'default_hairnet_required': true,
      'dwell_limit_min': null,
      'sort_order': 0,
      'assigned_count': 12,
      'created_at': '2026-12-11T00:00:00Z',
      'updated_at': '2026-12-11T00:00:00Z',
    };

void main() {
  late _FakeApiClient api;
  late PersonRoleRepositoryImpl repo;

  setUp(() {
    api = _FakeApiClient();
    repo = PersonRoleRepositoryImpl(apiClient: api);
  });

  test('getRoles unwraps {roles: [...]} and maps the fields', () async {
    api.answers['GET /api/v1/sites/s1/person-roles'] = {
      'roles': [_roleJson('r1', 'Worker')],
    };
    final roles = await repo.getRoles('s1');
    expect(roles.single.name, 'Worker');
    expect(roles.single.defaultAccess, RoleAccess.denied);
    expect(roles.single.assignedCount, 12);
    expect(roles.single.dwellLimitMin, isNull);
  });

  test('createRole posts the whole role and reads the bare answer', () async {
    api.answers['POST /api/v1/sites/s1/person-roles'] =
        _roleJson('r9', 'Quality');
    final created = await repo.createRole(
      's1',
      name: 'Quality',
      description: 'Inspectors',
      defaultAccess: RoleAccess.allowed,
      defaultMaskRequired: true,
      defaultHairnetRequired: false,
      dwellLimitMin: 60,
    );
    expect(created.id, 'r9');
    final body = api.calls.single.body as Map<String, dynamic>;
    expect(body['name'], 'Quality');
    expect(body['default_access'], 'allowed');
    expect(body['default_hairnet_required'], isFalse);
    expect(body['dwell_limit_min'], 60);
  });

  test('updateRole sends dwell_limit_min null to clear the limit', () async {
    api.answers['PATCH /api/v1/sites/s1/person-roles/r1'] =
        _roleJson('r1', 'Worker');
    await repo.updateRole(
      's1',
      'r1',
      name: 'Worker',
      defaultAccess: RoleAccess.denied,
      defaultMaskRequired: true,
      defaultHairnetRequired: true,
    );
    final body = api.calls.single.body as Map<String, dynamic>;
    // Present-and-null is the server's "clear it" signal; absent would
    // leave the old limit in place.
    expect(body.containsKey('dwell_limit_min'), isTrue);
    expect(body['dwell_limit_min'], isNull);
  });

  test('replaceRules drops empty cells and sends the whole matrix', () async {
    api.answers['PUT /api/v1/sites/s1/person-roles/r1/rules'] = {
      'role_id': 'r1',
      'rules': [
        {
          'id': 'rule-1',
          'role_id': 'r1',
          'zone_id': null,
          'zone_type': 'ppe_required',
          'access': 'allowed',
          'mask_required': null,
          'hairnet_required': null,
          'dwell_limit_min': null,
          'schedule': null,
        },
      ],
    };
    final saved = await repo.replaceRules('s1', 'r1', const [
      RoleZoneRule(zoneType: ZoneType.ppeRequired, access: RoleAccess.allowed),
      // All-inherit cell: the server rejects it; it must never be sent.
      RoleZoneRule(zoneId: 'z-store'),
    ]);
    expect(saved.single.zoneType, ZoneType.ppeRequired);
    final body = api.calls.single.body as Map<String, dynamic>;
    expect(body['rules'], hasLength(1));
    expect((body['rules'] as List).single['zone_type'], 'ppe_required');
  });

  test('getRules parses schedule windows', () async {
    api.answers['GET /api/v1/sites/s1/person-roles/r1/rules'] = {
      'role_id': 'r1',
      'rules': [
        {
          'id': 'rule-1',
          'role_id': 'r1',
          'zone_id': 'z-store',
          'zone_type': null,
          'access': 'allowed',
          'mask_required': null,
          'hairnet_required': null,
          'dwell_limit_min': 30,
          'schedule': {
            'windows': [
              {
                'days': [6],
                'start_min': 360,
                'end_min': 600
              },
            ],
          },
        },
      ],
    };
    final rules = await repo.getRules('s1', 'r1');
    expect(rules.single.zoneId, 'z-store');
    expect(rules.single.dwellLimitMin, 30);
    expect(rules.single.schedule?.windows.single.startMin, 360);
    expect(rules.single.schedule?.windows.single.days, {6});
  });

  test('updateSettings always sends visitor role and severity back', () async {
    api.answers['PUT /api/v1/sites/s1/role-rules/settings'] = {
      'site_id': 's1',
      'mode': 'enforce',
      'visitor_role_id': 'r-visitor',
      'severity_by_zone_type': {'restricted_entry': 'critical'},
      'updated_by': 'op-1',
      'updated_at': '2026-12-11T00:00:00Z',
    };
    final settings = await repo.updateSettings(
      's1',
      mode: RoleMode.enforce,
      visitorRoleId: 'r-visitor',
      severityByZoneType: const {'restricted_entry': 'critical'},
    );
    expect(settings.mode, RoleMode.enforce);
    final body = api.calls.single.body as Map<String, dynamic>;
    expect(body['mode'], 'enforce');
    expect(body['visitor_role_id'], 'r-visitor');
    expect(body['severity_by_zone_type'], {'restricted_entry': 'critical'});
  });

  test('getShadowSummary maps the counters', () async {
    api.answers['GET /api/v1/sites/s1/role-rules/shadow-summary'] = {
      'site_id': 's1',
      'from': '2026-12-04T00:00:00Z',
      'to': '2026-12-11T00:00:00Z',
      'would_violate': {'zone_access_denied': 4},
      'total_would_violate': 4,
      'suppressed': 9,
      'unknown_by_severity': {'critical': 1},
      'total_unknown': 1,
      'by_role': {'Worker': 4},
    };
    final shadow = await repo.getShadowSummary('s1');
    expect(shadow.totalWouldViolate, 4);
    expect(shadow.wouldViolate['zone_access_denied'], 4);
    expect(shadow.suppressed, 9);
    expect(shadow.unknownBySeverity['critical'], 1);
    expect(shadow.isEmpty, isFalse);
  });
}
