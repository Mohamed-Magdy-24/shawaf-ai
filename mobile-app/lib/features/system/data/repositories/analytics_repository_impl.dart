import '../../../../core/export/export_file.dart' as export_file;
import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../domain/camera_rows.dart';
import '../../domain/gate_line.dart';
import '../../domain/repositories/analytics_repository.dart';

/// The Reports reads over the two core transports: the daily and zone
/// reads go through [IApiClient.getRaw], which returns the server
/// document whole — the plain `get` unwraps a top-level `zones` key
/// (among others), which would silently change the zone-activity
/// payload's shape — the file downloads go through [MediaApi], and the
/// rest go through [IApiClient], whose calls and unwrapping the cards
/// were already written against.
class AnalyticsRepositoryImpl implements IAnalyticsRepository {
  final IApiClient _apiClient;
  final MediaApi _media;

  AnalyticsRepositoryImpl({
    required IApiClient apiClient,
    required MediaApi media,
  })  : _apiClient = apiClient,
        _media = media;

  @override
  Future<Map<String, dynamic>> getDailyAnalytics(String siteId,
          {required int days, required String metric}) async =>
      Map<String, dynamic>.from(await _apiClient.getRaw(
          '/api/v1/sites/$siteId/analytics/daily',
          queryParams: {'days': '$days', 'metric': metric}) as Map);

  @override
  Future<List<int>> downloadReportExport(String siteId, String format) =>
      _media.getBytes('/api/v1/sites/$siteId/report/export?format=$format');

  @override
  Future<List<int>> downloadTrendsExport(String siteId, int weeks) =>
      _media.getBytes('/api/v1/sites/$siteId/trends/export?weeks=$weeks');

  @override
  Future<void> saveExportFile(String filename, List<int> bytes) async {
    await export_file.saveExportFile(filename, bytes);
  }

  @override
  Future<Map<String, dynamic>> getZoneActivity(String siteId,
          {required String window}) async =>
      Map<String, dynamic>.from(await _apiClient.getRaw(
          '/api/v1/sites/$siteId/zones/activity',
          queryParams: {'window': window}) as Map);

  @override
  Future<Map<String, dynamic>> getZoneHourly(String siteId,
          {required int days}) async =>
      Map<String, dynamic>.from(await _apiClient.getRaw(
          '/api/v1/sites/$siteId/zones/hourly',
          queryParams: {'days': '$days'}) as Map);

  @override
  Future<Map<String, dynamic>> getZoneShifts(String siteId,
          {required int days}) async =>
      Map<String, dynamic>.from(await _apiClient.getRaw(
          '/api/v1/sites/$siteId/zones/shifts',
          queryParams: {'days': '$days'}) as Map);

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
