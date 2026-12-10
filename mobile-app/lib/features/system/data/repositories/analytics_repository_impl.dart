import '../../../../core/network/api_client.dart';
import '../../../../services/api_service.dart';
import '../../domain/camera_rows.dart';
import '../../domain/gate_line.dart';
import '../../domain/repositories/analytics_repository.dart';

/// The Reports reads over the two transports they already used: the
/// daily and zone reads and the file downloads keep going through
/// [ApiService], whose methods return the server document whole —
/// `IApiClient` unwraps a top-level `zones` key (among others), which
/// would silently change the zone-activity payload's shape — and the
/// rest go through [IApiClient], whose calls and unwrapping the cards
/// were already written against.
class AnalyticsRepositoryImpl implements IAnalyticsRepository {
  final IApiClient _apiClient;
  final ApiService _apiService;

  AnalyticsRepositoryImpl({
    required IApiClient apiClient,
    required ApiService apiService,
  })  : _apiClient = apiClient,
        _apiService = apiService;

  @override
  Future<Map<String, dynamic>> getDailyAnalytics(String siteId,
          {required int days, required String metric}) =>
      _apiService.getDailyAnalytics(siteId, days: days, metric: metric);

  @override
  Future<List<int>> downloadReportExport(String siteId, String format) =>
      _apiService.downloadReportExport(siteId, format);

  @override
  Future<List<int>> downloadTrendsExport(String siteId, int weeks) =>
      _apiService.downloadTrendsExport(siteId, weeks);

  @override
  Future<void> saveExportFile(String filename, List<int> bytes) async {
    await _apiService.saveExportFile(filename, bytes);
  }

  @override
  Future<Map<String, dynamic>> getZoneActivity(String siteId,
          {required String window}) =>
      _apiService.getZoneActivity(siteId, window: window);

  @override
  Future<Map<String, dynamic>> getZoneHourly(String siteId,
          {required int days}) =>
      _apiService.getZoneHourly(siteId, days: days);

  @override
  Future<Map<String, dynamic>> getZoneShifts(String siteId,
          {required int days}) =>
      _apiService.getZoneShifts(siteId, days: days);

  @override
  Future<Map<String, dynamic>> getFeedbackSummary(String siteId) async =>
      Map<String, dynamic>.from(
          await _apiClient.get('/api/v1/sites/$siteId/feedback/summary')
              as Map);

  @override
  Future<Map<String, dynamic>> getResponseStats(
          String siteId, int days) async =>
      Map<String, dynamic>.from(await _apiClient.get(
          '/api/v1/sites/$siteId/response-stats',
          queryParams: {'days': '$days'}) as Map);

  @override
  Future<Map<String, dynamic>> getResponseDaily(
          String siteId, int days) async =>
      Map<String, dynamic>.from(await _apiClient.get(
          '/api/v1/sites/$siteId/response-daily',
          queryParams: {'days': '$days'}) as Map);

  @override
  Future<Map<String, dynamic>> getTrends(String siteId, int weeks) async =>
      Map<String, dynamic>.from(await _apiClient.get(
          '/api/v1/sites/$siteId/trends',
          queryParams: {'weeks': '$weeks'}) as Map);

  @override
  Future<Map<String, dynamic>> getCameraUptime(
          String siteId, int days) async =>
      Map<String, dynamic>.from(await _apiClient.get(
          '/api/v1/sites/$siteId/camera-uptime',
          queryParams: {'days': '$days'}) as Map);

  @override
  Future<Map<String, dynamic>> getZoneThroughput(
          String siteId, int days) async =>
      Map<String, dynamic>.from(await _apiClient.get(
          '/api/v1/sites/$siteId/zone-throughput',
          queryParams: {'days': '$days'}) as Map);

  @override
  Future<Map<String, dynamic>> getHeatmap(
          String siteId, String cameraId, int days) async =>
      Map<String, dynamic>.from(await _apiClient.get(
          '/api/v1/sites/$siteId/cameras/$cameraId/heatmap',
          queryParams: {'days': '$days'}) as Map);

  @override
  Future<Map<String, dynamic>> getGateCounts(
          String siteId, int days) async =>
      Map<String, dynamic>.from(await _apiClient.get(
          '/api/v1/sites/$siteId/gate-counts',
          queryParams: {'days': '$days'}) as Map);

  @override
  Future<List<Map<String, dynamic>>> getCameras(String siteId) async =>
      cameraRows(await _apiClient.get('/api/v1/sites/$siteId/cameras'));

  @override
  Future<List<double>?> getGateLine(String siteId, String cameraId) async =>
      parseGateLine((await _apiClient
              .get('/api/v1/sites/$siteId/cameras/$cameraId/gate-line') as Map)
          ['line']);

  @override
  Future<void> saveGateLine(
      String siteId, String cameraId, List<double>? line) async {
    if (line == null) {
      await _apiClient.delete('/api/v1/sites/$siteId/cameras/$cameraId/gate-line');
    } else {
      await _apiClient.put('/api/v1/sites/$siteId/cameras/$cameraId/gate-line',
          body: {'line': line});
    }
  }
}
