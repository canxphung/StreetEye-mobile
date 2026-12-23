import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../radar/radar_models.dart';
import '../telemetry/diagnostics_log.dart';
import 'route_snapshot.dart';

class ApiException implements Exception {
  const ApiException(this.statusCode, {this.requestId, this.errorCode});

  final int statusCode;
  final String? requestId;
  final String? errorCode;

  /// Other 4xx answers mean the request itself is wrong, so repeating it is pointless.
  bool get canRetry => statusCode >= 500 || statusCode == 408 || statusCode == 429;

  @override
  String toString() =>
      'ApiException: HTTP $statusCode${errorCode != null ? ' ($errorCode)' : ''}';
}

/// Authenticated contributor profile returned by `GET /api/v1/me`.
class ContributorInfo {
  const ContributorInfo({
    required this.contributorId,
    required this.role,
    required this.disabled,
  });

  factory ContributorInfo.fromJson(Object? payload) {
    final json = payload as Map<String, dynamic>;
    return ContributorInfo(
      contributorId: json['contributor_id'] as String,
      role: json['role'] as String,
      disabled: json['disabled'] as bool,
    );
  }

  final String contributorId;
  final String role;
  final bool disabled;
}

/// Result wrapper carrying HTTP trace headers alongside parsed data.
class ApiResult<T> {
  const ApiResult({
    required this.data,
    required this.statusCode,
    this.requestId,
    this.serverRevision,
    this.rawBody,
  });

  final T data;
  final int statusCode;
  final String? requestId;
  final String? serverRevision;
  final String? rawBody;
}

/// Health readiness payload returned by `GET /health/ready`.
class HealthReadyInfo {
  const HealthReadyInfo({
    required this.statusCode,
    required this.status,
    required this.database,
    this.requestId,
    this.serverRevision,
  });

  final int statusCode;
  final String status;
  final String database;
  final String? requestId;
  final String? serverRevision;

  bool get isReady => statusCode == 200 && status == 'ready';
}

class StreetEyeApi {
  StreetEyeApi({
    http.Client? client,
    String? baseUrl,
    this.timeout = const Duration(seconds: 60),
    this.diagnostics,
  })  : _client = client ?? http.Client(),
        _baseUrl = Uri.parse(baseUrl ?? defaultBaseUrl);

  static const defaultBaseUrl = String.fromEnvironment(
    'STREETEYE_API',
    defaultValue: 'https://streeteye-api.onrender.com',
  );

  final http.Client _client;
  final Uri _baseUrl;
  final DiagnosticsLog? diagnostics;

  /// Render's free plan sleeps when idle and needs around 20 seconds to wake up.
  final Duration timeout;

  Uri resolve(String path) => _baseUrl.resolve(path);

  Future<HealthReadyInfo> checkHealthReady() async {
    final response = await _client.get(_baseUrl.resolve('/health/ready')).timeout(timeout);
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    String status = 'unknown';
    String db = 'unknown';
    try {
      final json = jsonDecode(body) as Map;
      status = (json['status'] as String?) ?? 'unknown';
      final checks = json['checks'];
      if (checks is Map && checks['database'] is String) {
        db = checks['database'] as String;
      }
    } on Object {
      // Non-JSON error pages fall back to statusCode.
    }
    final requestId = response.headers['x-request-id'];
    final revision = response.headers['x-streeteye-revision'];
    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: 'GET',
      path: '/health/ready',
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      note: '$status (db: $db)',
    ));
    return HealthReadyInfo(
      statusCode: response.statusCode,
      status: status,
      database: db,
      requestId: requestId,
      serverRevision: revision,
    );
  }

  Future<ApiResult<ClientConfig>> getConfig() async {
    final response = await _client.get(_baseUrl.resolve('/api/v1/config')).timeout(timeout);
    final requestId = response.headers['x-request-id'];
    final revision = response.headers['x-streeteye-revision'];
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    final errorCode = response.statusCode >= 400 ? _parseErrorCode(body) : null;
    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: 'GET',
      path: '/api/v1/config',
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      errorCode: errorCode,
    ));
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: requestId, errorCode: errorCode);
    }
    return ApiResult(
      data: ClientConfig.fromJson(jsonDecode(body)),
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      rawBody: body,
    );
  }

  Future<ApiResult<ContributorInfo>> getMe(String accessToken) async {
    final response = await _client
        .get(
          _baseUrl.resolve('/api/v1/me'),
          headers: {'Authorization': 'Bearer $accessToken'},
        )
        .timeout(timeout);
    final requestId = response.headers['x-request-id'];
    final revision = response.headers['x-streeteye-revision'];
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    final errorCode = response.statusCode >= 400 ? _parseErrorCode(body) : null;
    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: 'GET',
      path: '/api/v1/me',
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      errorCode: errorCode,
    ));
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: requestId, errorCode: errorCode);
    }
    return ApiResult(
      data: ContributorInfo.fromJson(jsonDecode(body)),
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      rawBody: body,
    );
  }

  /// Reads one report submitted by the current contributor (`GET /api/v1/reports/{id}`).
  Future<ApiResult<Map<String, dynamic>>> getOwnReport(String reportId, String accessToken) async {
    final path = '/api/v1/reports/${Uri.encodeComponent(reportId)}';
    final response = await _client
        .get(
          _baseUrl.resolve(path),
          headers: {'Authorization': 'Bearer $accessToken'},
        )
        .timeout(timeout);
    final requestId = response.headers['x-request-id'];
    final revision = response.headers['x-streeteye-revision'];
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    final errorCode = response.statusCode >= 400 ? _parseErrorCode(body) : null;

    String? clientEventId;
    if (response.statusCode == 200) {
      try {
        final decoded = jsonDecode(body) as Map;
        final obs = decoded['observation'];
        if (obs is Map && obs['client_event_id'] is String) {
          clientEventId = obs['client_event_id'] as String;
        }
      } on Object {
        clientEventId = null;
      }
    }

    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: 'GET',
      path: path,
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      reportId: reportId,
      clientEventId: clientEventId,
      errorCode: errorCode,
    ));

    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: requestId, errorCode: errorCode);
    }
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    return ApiResult(
      data: decoded,
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      rawBody: body,
    );
  }

  /// Reads open hazards inside a viewport bounding box (`GET /api/v1/hazards`).
  ///
  /// Public preview endpoint used on B2 before a trip starts; active navigation
  /// uses atomic `route-snapshots` instead.
  Future<ApiResult<List<HazardPoint>>> listHazards({
    required String dataMode,
    required double minLongitude,
    required double minLatitude,
    required double maxLongitude,
    required double maxLatitude,
    int limit = 100,
  }) async {
    final uri = _baseUrl.resolve('/api/v1/hazards').replace(queryParameters: {
      'data_mode': dataMode,
      'min_longitude': minLongitude.toString(),
      'min_latitude': minLatitude.toString(),
      'max_longitude': maxLongitude.toString(),
      'max_latitude': maxLatitude.toString(),
      'limit': limit.toString(),
    });
    final response = await _client.get(uri).timeout(timeout);
    final requestId = response.headers['x-request-id'];
    final revision = response.headers['x-streeteye-revision'];
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    final errorCode = response.statusCode >= 400 ? _parseErrorCode(body) : null;
    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: 'GET',
      path: '/api/v1/hazards',
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      errorCode: errorCode,
    ));
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: requestId, errorCode: errorCode);
    }
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final rawList = (decoded['hazards'] as List?) ?? const [];
    final hazards = [
      for (final item in rawList)
        if (item is Map<String, dynamic>) HazardPoint.fromJson(item),
    ];
    return ApiResult(
      data: hazards,
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      rawBody: body,
    );
  }

  Future<RouteSnapshot> createRouteSnapshot(RouteRequest request) async =>
      (await createRouteSnapshotWithMeta(request)).data;

  Future<ApiResult<RouteSnapshot>> createRouteSnapshotWithMeta(RouteRequest request) async {
    final response = await _client
        .post(
          _baseUrl.resolve('/api/v1/route-snapshots'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(request.toJson()),
        )
        .timeout(timeout);
    final requestId = response.headers['x-request-id'];
    final revision = response.headers['x-streeteye-revision'];
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    final errorCode = response.statusCode >= 400 ? _parseErrorCode(body) : null;
    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: 'POST',
      path: '/api/v1/route-snapshots',
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
      errorCode: errorCode,
      note: 'rev=${request.routeRevision}',
    ));
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: requestId, errorCode: errorCode);
    }
    return ApiResult(
      data: RouteSnapshot.fromJson(jsonDecode(body)),
      statusCode: response.statusCode,
      requestId: requestId,
      serverRevision: revision,
    );
  }

  /// Sends a report, verification, or E4 type correction. [body] goes out
  /// byte for byte so a resend matches the first attempt. Non-2xx answers are
  /// returned, not thrown; lost connections and timeouts throw.
  Future<ContributionResponse> postContribution(
    String path,
    String body,
    String accessToken, {
    String method = 'POST',
  }) async {
    final uri = _baseUrl.resolve(path);
    final headers = {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $accessToken',
    };
    final http.Response response = switch (method.toUpperCase()) {
      'PATCH' => await _client.patch(uri, headers: headers, body: body).timeout(timeout),
      _ => await _client.post(uri, headers: headers, body: body).timeout(timeout),
    };
    final parsed = ContributionResponse.from(response);

    String? clientEventId;
    String? reportId;
    try {
      final reqJson = jsonDecode(body);
      if (reqJson is Map && reqJson['client_event_id'] is String) {
        clientEventId = reqJson['client_event_id'] as String;
      }
      if (parsed.accepted) {
        final resJson = jsonDecode(parsed.body);
        if (resJson is Map) {
          if (resJson['report_id'] is String) reportId = resJson['report_id'] as String;
          clientEventId ??= resJson['client_event_id'] as String?;
        }
      }
    } on Object {
      // Best-effort ID extraction for diagnostics only.
    }

    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: method.toUpperCase(),
      path: path,
      statusCode: parsed.statusCode,
      requestId: parsed.requestId,
      serverRevision: parsed.serverRevision,
      clientEventId: clientEventId,
      reportId: reportId,
      replayed: parsed.replayed,
      errorCode: parsed.errorCode,
    ));

    return parsed;
  }

  /// Uploads raw JPEG/PNG/WebP evidence photo bytes to `POST /api/v1/reports/{id}/photos`.
  ///
  /// Uses [idempotencyKey] (UUID) so resends never duplicate the photo row.
  Future<ContributionResponse> uploadReportPhoto({
    required String reportId,
    required String idempotencyKey,
    required String mimeType,
    required List<int> bytes,
    required String accessToken,
  }) async {
    final path = '/api/v1/reports/${Uri.encodeComponent(reportId)}/photos';
    final response = await _client
        .post(
          _baseUrl.resolve(path),
          headers: {
            'Content-Type': mimeType,
            'Idempotency-Key': idempotencyKey,
            'Authorization': 'Bearer $accessToken',
          },
          body: bytes,
        )
        .timeout(timeout);
    final parsed = ContributionResponse.from(response);
    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: 'POST',
      path: path,
      statusCode: parsed.statusCode,
      requestId: parsed.requestId,
      serverRevision: parsed.serverRevision,
      reportId: reportId,
      clientEventId: idempotencyKey,
      replayed: parsed.replayed,
      errorCode: parsed.errorCode,
    ));
    return parsed;
  }

  static String? _parseErrorCode(String body) {
    try {
      final error = (jsonDecode(body) as Map)['error'] as Map;
      return error['code'] as String?;
    } on Object {
      return null;
    }
  }

  void close() => _client.close();
}

class ContributionResponse {
  const ContributionResponse({
    required this.statusCode,
    required this.body,
    this.replayed = false,
    this.errorCode,
    this.retryAfter,
    this.requestId,
    this.serverRevision,
  });

  factory ContributionResponse.from(http.Response response) {
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    String? errorCode;
    if (response.statusCode >= 400) {
      errorCode = StreetEyeApi._parseErrorCode(body);
    }
    final seconds = int.tryParse(response.headers['retry-after'] ?? '');
    return ContributionResponse(
      statusCode: response.statusCode,
      body: body,
      replayed: response.headers['idempotency-replayed'] == 'true',
      errorCode: errorCode,
      retryAfter: seconds == null || seconds < 0 ? null : Duration(seconds: seconds),
      requestId: response.headers['x-request-id'],
      serverRevision: response.headers['x-streeteye-revision'],
    );
  }

  final int statusCode;
  final String body;

  /// True when the server had already stored this event and sent back the first receipt.
  final bool replayed;

  /// The `error.code` of an error answer, such as OUTSIDE_PILOT.
  final String? errorCode;
  final Duration? retryAfter;
  final String? requestId;
  final String? serverRevision;

  /// 201 for a new event, 200 when the server replays the receipt of a resend.
  bool get accepted => statusCode == 200 || statusCode == 201;

  /// Server trouble or rate limiting: the same request may succeed later.
  bool get canRetry => statusCode >= 500 || statusCode == 408 || statusCode == 429;
}
