import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../errors/exceptions.dart';
import 'api_client.dart';

class UploadFile {
  final String name;
  final Uint8List bytes;
  const UploadFile(this.name, this.bytes);
}

/// Authenticated binary download and multipart upload, next to the JSON [IApiClient].
class MediaApi {
  final IApiClient _api;
  final http.Client _http;
  final String? _baseUrlOverride;
  String get baseUrl => _baseUrlOverride ?? AppConfig.apiBaseUrl;
  MediaApi(this._api, {http.Client? httpClient, String? baseUrl})
      : _http = httpClient ?? http.Client(),
        _baseUrlOverride = baseUrl;

  Uri _uri(String endpoint) => Uri.parse('$baseUrl${endpoint.startsWith('/') ? endpoint : '/$endpoint'}');
  Map<String, String> get _auth => {if ((_api.authToken ?? '').isNotEmpty) 'Authorization': 'Bearer ${_api.authToken}'};

  Future<Uint8List> getBytes(String endpoint,
      {Duration timeout = const Duration(seconds: 15)}) async {
    var res = await _http.get(_uri(endpoint), headers: _auth).timeout(timeout);
    if (res.statusCode == 401 && await _api.refreshAuthToken()) {
      res = await _http.get(_uri(endpoint), headers: _auth).timeout(timeout);
    }
    _check(res);
    return res.bodyBytes;
  }

  /// Whether an absolute media URL currently answers, checked with a HEAD
  /// request so no evidence bytes move. The URL carries its own credential
  /// (a media ticket), so no Authorization header is sent. Every failure —
  /// expired ticket, missing file, network — reads as false. This is the
  /// probe the legacy media-reachability check performed for ticketed
  /// clip URLs.
  Future<bool> headOk(String url) async {
    try {
      final res =
          await _http.head(Uri.parse(url)).timeout(const Duration(seconds: 5));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Returns the decoded JSON body. A 422 (every file refused) still returns the per-file reasons.
  Future<Map<String, dynamic>> postFiles(String endpoint, {required String field, required List<UploadFile> files, Map<String, String> fields = const {}}) async {
    Future<http.Response> send() async {
      final req = http.MultipartRequest('POST', _uri(endpoint))..headers.addAll(_auth);
      req.fields.addAll(fields);
      for (final f in files) {
        req.files.add(http.MultipartFile.fromBytes(field, f.bytes, filename: f.name));
      }
      return http.Response.fromStream(await _http.send(req).timeout(const Duration(seconds: 60)));
    }

    var res = await send();
    if (res.statusCode == 401 && await _api.refreshAuthToken()) res = await send();
    if (res.statusCode != 422) _check(res);
    final body = jsonDecode(res.body);
    return body is Map<String, dynamic> ? body : <String, dynamic>{};
  }

  void _check(http.Response res) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    if (res.statusCode == 401) throw const AuthException('Session expired or unauthorized credentials');
    if (res.statusCode == 403) throw const ForbiddenException('Only an administrator can do this.');
    throw ServerException(friendlyHttpError(res.statusCode), res.statusCode);
  }
}
