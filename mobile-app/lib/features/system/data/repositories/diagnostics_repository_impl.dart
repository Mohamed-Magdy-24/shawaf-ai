import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../../../core/config/app_config.dart';
import '../../domain/repositories/diagnostics_repository.dart';

/// The health read, called exactly as the diagnostics page called it
/// before: a plain GET on the server's unauthenticated health endpoint
/// with a five-second budget; anything but a 200 is a failure.
class DiagnosticsRepositoryImpl implements IDiagnosticsRepository {
  final http.Client _client;

  DiagnosticsRepositoryImpl({http.Client? client})
      : _client = client ?? http.Client();

  @override
  Future<Map<String, dynamic>> getHealth() async {
    final r = await _client
        .get(Uri.parse('${AppConfig.apiBaseUrl}/healthz'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) throw StateError('health failed');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }
}
