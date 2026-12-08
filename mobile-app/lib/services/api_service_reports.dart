part of 'api_service.dart';

/// Analytics, violations, incidents, person profiles and report export.
mixin _ApiReports on _ApiCore {
  /// By-day violation counts for the Reports page. Day boundaries are computed by the server
  /// in the site's timezone. [metric] is all, open, resolved or identified.
  Future<Map<String, dynamic>> getDailyAnalytics(String siteId,
      {required int days, String metric = 'all'}) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/analytics/daily')
        .replace(queryParameters: {'days': '$days', 'metric': metric});
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    throw Exception(friendlyHttpError(response.statusCode));
  }

  /// How long each zone of the site was occupied in a window ([window] is today, 24h or 7d). Zone level only.
  Future<Map<String, dynamic>> getZoneActivity(String siteId,
      {String window = 'today'}) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/zone-activity')
        .replace(queryParameters: {'window': window});
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    throw Exception(friendlyHttpError(response.statusCode));
  }

  /// Occupied minutes per hour of the day (site-local), per zone and in total.
  Future<Map<String, dynamic>> getZoneHourly(String siteId,
      {int days = 7}) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/zone-activity/hourly')
        .replace(queryParameters: {'days': '$days'});
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    throw Exception(friendlyHttpError(response.statusCode));
  }

  /// Occupancy of each zone during each shift of the site.
  Future<Map<String, dynamic>> getZoneShifts(String siteId, {int days = 7}) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/zone-activity/shifts').replace(queryParameters: {'days': '$days'});
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) return jsonDecode(response.body) as Map<String, dynamic>;
    throw Exception(friendlyHttpError(response.statusCode));
  }

  /// Violations List
  Future<List<Map<String, dynamic>>> getViolations(String siteId,
      {String? status,
      String? type,
      String? personId,
      String? cameraId,
      String? startDate,
      String? endDate,
      String? date}) async {
    final queryParams = <String, String>{'site_id': siteId};
    if (date != null && date.isNotEmpty) queryParams['date'] = date;
    if (status != null && status.isNotEmpty) queryParams['status'] = status;
    if (type != null && type.isNotEmpty) queryParams['type'] = type;
    if (personId != null && personId.isNotEmpty) {
      queryParams['person_id'] = personId;
    }
    if (cameraId != null && cameraId.isNotEmpty) {
      queryParams['camera_id'] = cameraId;
    }
    if (startDate != null && startDate.isNotEmpty) {
      queryParams['start_date'] = startDate;
    }
    if (endDate != null && endDate.isNotEmpty) {
      queryParams['end_date'] = endDate;
    }

    final uri = Uri.parse('$baseUrl/api/v1/violations')
        .replace(queryParameters: queryParams);
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 8));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      if (data is List) {
        return data.cast<Map<String, dynamic>>();
      } else if (data is Map) {
        if (data['data'] is List) {
          return (data['data'] as List).cast<Map<String, dynamic>>();
        } else if (data['violations'] is List) {
          return (data['violations'] as List).cast<Map<String, dynamic>>();
        }
      }
      return [];
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  Future<Map<String, dynamic>> _cleanCall(Future<http.Response> Function() send) async {
    final response = await send().timeout(const Duration(seconds: 30));
    Map<String, dynamic> body = const {};
    try {
      final b = jsonDecode(response.body);
      if (b is Map<String, dynamic>) body = b;
    } catch (_) {}
    if (response.statusCode == 200) return body;
    final err = body['error'];
    final msg = err is Map<String, dynamic> && err['message'] is String ? err['message'] as String : friendlyHttpError(response.statusCode);
    throw Exception(msg);
  }

  /// Admin only: deletes one violation, its event row and its snapshot and clip files.
  Future<Map<String, dynamic>> deleteViolation(String siteId, String violationId) =>
      _cleanCall(() => _client.delete(Uri.parse('$baseUrl/api/v1/sites/$siteId/violations/$violationId'), headers: _headers()));

  /// Admin only: deletes every violation of the site (or those older than [olderThanDays]) with their files.
  Future<Map<String, dynamic>> cleanViolations(String siteId, {int? olderThanDays}) =>
      _cleanCall(() => _client.post(Uri.parse('$baseUrl/api/v1/sites/$siteId/violations/clean'),
          headers: _headers(), body: jsonEncode({'confirm': 'DELETE', if (olderThanDays != null) 'older_than_days': olderThanDays})));

  /// Single Violation Detail
  Future<Map<String, dynamic>> getViolationDetail(String violationId) async {
    final uri = Uri.parse('$baseUrl/api/v1/violations/$violationId');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// Mutate Violation Workflow State
  Future<Map<String, dynamic>> transitionViolation(
      String violationId, String action,
      {String? notes}) async {
    final cleanAction = action.toLowerCase().trim();
    final uri =
        Uri.parse('$baseUrl/api/v1/violations/$violationId/$cleanAction');
    final response = await _client
        .post(uri,
            headers: _headers(), body: jsonEncode({'notes': notes ?? ''}))
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  Future<List<int>> getViolationSnapshot(String violationId,
      {bool download = false}) async {
    final uri = Uri.parse(
        '$baseUrl/api/v1/violations/${Uri.encodeComponent(violationId)}/snapshot${download ? '?download=1' : ''}');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw Exception('Snapshot unavailable (HTTP ${response.statusCode})');
    }
    return response.bodyBytes;
  }

  /// Video clip for a violation. Returns null while no clip exists (HTTP 404), for example
  /// when it is still being recorded or none was recorded.
  Future<List<int>?> getViolationClip(String violationId,
      {bool download = false}) async {
    final uri = Uri.parse(
        '$baseUrl/api/v1/violations/${Uri.encodeComponent(violationId)}/clip${download ? '?download=1' : ''}');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 60));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw Exception('Clip unavailable (HTTP ${response.statusCode})');
    }
    return response.bodyBytes;
  }

  /// Mints a short-lived media ticket for one evidence asset of a violation
  /// (the ADR-017 ticket pattern, mirrored for media) and returns the
  /// absolute URL of the asset with the ticket attached. A media element
  /// cannot send an Authorization header, so the ticket in the URL is the
  /// credential; it stays valid for the server's window (120 s) and may be
  /// re-requested inside it. Throws on any failure — callers fall back to
  /// the byte downloads above.
  Future<String> mintViolationMediaTicket(String violationId, String kind) async {
    final uri = Uri.parse(
        '$baseUrl/api/v1/violations/${Uri.encodeComponent(violationId)}/media-ticket');
    final response = await _client
        .post(uri, headers: _headers(), body: jsonEncode({'kind': kind}))
        .timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) {
      throw Exception('Media ticket unavailable (HTTP ${response.statusCode})');
    }
    final body = jsonDecode(response.body);
    final data = body is Map<String, dynamic>
        ? (body['data'] as Map<String, dynamic>? ?? body)
        : const <String, dynamic>{};
    final path = data['url'] as String?;
    if (path == null || path.isEmpty) {
      throw Exception('Malformed media-ticket response: missing url field');
    }
    return '$baseUrl$path';
  }

  /// Whether a ticketed media URL currently answers, checked with a HEAD
  /// request so no evidence bytes move. Every failure — expired ticket,
  /// missing file, network — reads as false.
  Future<bool> mediaUrlReachable(String url) async {
    try {
      final response =
          await _client.head(Uri.parse(url)).timeout(const Duration(seconds: 5));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// One cross-camera incident (journey) with its stops and linked violations.
  Future<Map<String, dynamic>> getJourney(String siteId, String id) async {
    final uri = Uri.parse(
        '$baseUrl/api/v1/sites/${Uri.encodeComponent(siteId)}/journeys/${Uri.encodeComponent(id)}');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw Exception('Incident unavailable (HTTP ${response.statusCode})');
    }
    final body = jsonDecode(response.body);
    return body is Map<String, dynamic>
        ? (body['data'] as Map<String, dynamic>? ?? body)
        : <String, dynamic>{};
  }

  /// The combined clip of an incident; null while none exists (404).
  Future<List<int>?> getJourneyClip(String siteId, String id) async {
    final uri = Uri.parse(
        '$baseUrl/api/v1/sites/${Uri.encodeComponent(siteId)}/journeys/${Uri.encodeComponent(id)}/clip');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 60));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw Exception('Clip unavailable (HTTP ${response.statusCode})');
    }
    return response.bodyBytes;
  }

  /// The head crop that matched the person, or null when there is none or this user may not see
  /// biometric photos (404 / 403).
  Future<List<int>?> getJourneyIdentityPhoto(String siteId, String id) async {
    final uri = Uri.parse(
        '$baseUrl/api/v1/sites/${Uri.encodeComponent(siteId)}/journeys/${Uri.encodeComponent(id)}/identity-photo');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 404 || response.statusCode == 403) return null;
    if (response.statusCode != 200) {
      throw Exception('Photo unavailable (HTTP ${response.statusCode})');
    }
    return response.bodyBytes;
  }

  /// Person Profile Dossier
  Future<Map<String, dynamic>> getPersonProfile(
      String siteId, String personId) async {
    final uri = Uri.parse('$baseUrl/api/v1/persons/$personId?site_id=$siteId');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// Report Export (CSV or XLSX raw bytes)
  /// The weekly trends of a site as a spreadsheet file (CSV), straight from the server.
  Future<List<int>> downloadTrendsExport(String siteId, int weeks) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/trends')
        .replace(queryParameters: {'weeks': '$weeks', 'format': 'csv'});
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 200) return response.bodyBytes;
    throw Exception(friendlyHttpError(response.statusCode));
  }

  Future<List<int>> downloadReportExport(String siteId, String format,
      {String? startDate, String? endDate}) async {
    final queryParams = <String, String>{
      'site_id': siteId,
      'format': format.toLowerCase(),
    };
    if (startDate != null && startDate.isNotEmpty) {
      queryParams['start_date'] = startDate;
    }
    if (endDate != null && endDate.isNotEmpty) {
      queryParams['end_date'] = endDate;
    }

    final uri = Uri.parse('$baseUrl/api/v1/reports/export')
        .replace(queryParameters: queryParams);
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 15));

    if (response.statusCode == 200) {
      return response.bodyBytes;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// Saves bytes using only the implementation supported by this platform.
  Future<String> saveExportFile(String filename, List<int> bytes) =>
      export_file.saveExportFile(filename, bytes);

  /// Live roundtrip API latency measurement
  Future<double> measureApiLatency() async {
    final sw = Stopwatch()..start();
    try {
      final uri = Uri.parse('$baseUrl/healthz');
      await _client.get(uri).timeout(const Duration(seconds: 3));
      sw.stop();
      return sw.elapsedMicroseconds / 1000.0;
    } catch (_) {
      sw.stop();
      return 0.0;
    }
  }
}
