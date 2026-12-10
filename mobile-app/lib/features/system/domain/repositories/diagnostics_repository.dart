/// The one read behind the system status page: the backend health
/// document. The endpoint is unauthenticated and answered by the server
/// itself, so this read does not go through `IApiClient` (which would
/// attach the operator's session to it); the implementation calls it
/// exactly as the page did before.
abstract class IDiagnosticsRepository {
  /// The backend health document (status, components, uptime).
  Future<Map<String, dynamic>> getHealth();
}
