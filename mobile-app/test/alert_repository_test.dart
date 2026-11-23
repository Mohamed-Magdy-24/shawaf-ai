import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shawaf_ai_mobile/services/api_service.dart';
import 'package:shawaf_ai_mobile/features/alerts/data/repositories/alert_repository_impl.dart';

void main() {
 test('inbox reads violations and resolve validates the persisted response', () async {
  final paths=<String>[];
  final api=ApiService(baseUrl:'http://localhost',client:MockClient((r) async {
   paths.add(r.url.path);
   expect(r.headers['Authorization'],'Bearer session');
   if(r.url.path=='/api/v1/violations') {
    expect(r.url.queryParameters['site_id'],'site');
    return http.Response(jsonEncode({'data':[{'id':'violation','site_id':'site','camera_id':'camera','type':'NO_HELMET','status':'NEW','snapshot_path':'snapshot.jpg','person_id':'employee','created_at':'2026-11-23T09:00:00Z'}]}),200);
   }
   if(r.method=='GET') return http.Response('{"id":"violation","site_id":"site"}',200);
   expect(jsonDecode(r.body)['notes'],'area safe');
   return http.Response('{"id":"violation","status":"RESOLVED"}',200);
  }));
  api.setAuthToken('session');
  final repo=AlertRepositoryImpl(apiService:api);
  final alerts=await repo.getAlertsInbox('site');
  expect(alerts.single.id,'violation');
  expect(alerts.single.snapshotUrl,'snapshot.jpg');
  expect(alerts.single.employeeId,'employee');
  expect(await repo.executeAlertAction('site','violation','RESOLVE','area safe'),isTrue);
  expect(paths,['/api/v1/violations','/api/v1/violations/violation','/api/v1/violations/violation/resolve']);
 });
 test('failed mutation never reports success', () async {
  final repo=AlertRepositoryImpl(apiService:ApiService(baseUrl:'http://localhost',client:MockClient((r) async => r.method=='GET' ? http.Response('{"site_id":"site"}',200) : http.Response('database write failed',500))));
  expect(()=>repo.executeAlertAction('site','v','RESOLVE','safe'),throwsException);
 });
}
