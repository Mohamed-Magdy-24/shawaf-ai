/// Every read and file export behind the Reports page and its cards.
///
/// The report payloads are server documents (per-day counts, zone rows,
/// weekly series) that the page and each card project in their own way,
/// so the reads return the decoded document, exactly as the loader
/// hooks the widgets already accept return it. The four zone and daily
/// reads go through `IApiClient.getRaw` and the two file downloads
/// through `MediaApi` (see the implementation for why); the rest go
/// through `IApiClient`. No widget talks to either transport directly.
abstract class IAnalyticsRepository {
  /// By-day violation counts for the Reports page. Day boundaries are
  /// computed by the server in the site's timezone. [metric] is all,
  /// open, resolved or identified.
  Future<Map<String, dynamic>> getDailyAnalytics(String siteId,
      {required int days, required String metric});

  /// The violations report as a file (CSV or XLSX raw bytes).
  Future<List<int>> downloadReportExport(String siteId, String format);

  /// The weekly trends of a site as a CSV file (raw bytes).
  Future<List<int>> downloadTrendsExport(String siteId, int weeks);

  /// Saves downloaded bytes to the file the operator asked for.
  Future<void> saveExportFile(String filename, List<int> bytes);

  /// How long each zone of the site was occupied in a window
  /// ([window] is today, 24h or 7d). Zone level only.
  Future<Map<String, dynamic>> getZoneActivity(String siteId,
      {required String window});

  /// Occupied minutes per hour of the day (site-local), per zone and in total.
  Future<Map<String, dynamic>> getZoneHourly(String siteId,
      {required int days});

  /// Occupancy of each zone during each shift of the site.
  Future<Map<String, dynamic>> getZoneShifts(String siteId,
      {required int days});

  /// Per alarm type: how many alarms the operators judged and what share
  /// was right.
  Future<Map<String, dynamic>> getFeedbackSummary(String siteId);

  /// How fast the team reacts to alerts over the last [days].
  Future<Map<String, dynamic>> getResponseStats(String siteId, int days);

  /// Day by day: how long alerts waited before a person acknowledged or
  /// closed them, over the last [days].
  Future<Map<String, dynamic>> getResponseDaily(String siteId, int days);

  /// Week by week site numbers over the last [weeks].
  Future<Map<String, dynamic>> getTrends(String siteId, int weeks);

  /// How much of the time each camera was sending heartbeats, over the
  /// last [days].
  Future<Map<String, dynamic>> getCameraUptime(String siteId, int days);

  /// Per zone over the last [days]: visits and occupied time.
  Future<Map<String, dynamic>> getZoneThroughput(String siteId, int days);

  /// Where people stood in one camera's picture over the last [days].
  Future<Map<String, dynamic>> getHeatmap(
      String siteId, String cameraId, int days);

  /// People counted in and out at the gates over the last [days].
  Future<Map<String, dynamic>> getGateCounts(String siteId, int days);

  /// The site's cameras, as rows (camera_id, name, ...).
  Future<List<Map<String, dynamic>>> getCameras(String siteId);

  /// One camera's gate counting line ([x1, y1, x2, y2]), or null when the
  /// camera has none.
  Future<List<double>?> getGateLine(String siteId, String cameraId);

  /// Saves one camera's gate counting line; a null line clears it.
  Future<void> saveGateLine(
      String siteId, String cameraId, List<double>? line);
}
