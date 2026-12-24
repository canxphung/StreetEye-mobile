import 'dart:convert';
import 'package:http/http.dart' as http;
import '../offline/streeteye_api.dart';
import '../telemetry/diagnostics_log.dart';
import 'map_models.dart';
import 'map_service.dart';
import 'route_converter.dart';

/// Calls the backend map proxy endpoints (so VietMap service keys stay on server):
/// - `GET /api/v1/maps/autocomplete?q=...`
/// - `GET /api/v1/maps/place?ref_id=...`
/// - `POST /api/v1/maps/route` (`vehicle: motorcycle`, `points_encoded: false`)
///
/// The current deployed backend OpenAPI 0.3.0 does not expose these routes yet;
/// use [SampleMapService] until P5 deploys them.
class BackendMapService implements MapService {
  BackendMapService({
    required String baseUrl,
    http.Client? client,
    this.diagnostics,
    this.timeout = const Duration(seconds: 30),
    this.tileStatus = MapTileStatus.ready,
  })  : _baseUrl = Uri.parse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/'),
        _client = client ?? http.Client();

  final Uri _baseUrl;
  final http.Client _client;
  final DiagnosticsLog? diagnostics;
  final Duration timeout;

  int _revisionCounter = 0;

  @override
  MapRouteSource get source => MapRouteSource.live;

  @override
  final MapTileStatus tileStatus;

  @override
  Future<List<PlaceSuggestion>> searchPlaces(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final uri = _baseUrl.resolve('api/v1/maps/autocomplete').replace(queryParameters: {'q': trimmed});
    final response = await _client.get(uri).timeout(timeout);
    _log('GET', '/api/v1/maps/autocomplete', response);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: response.headers['x-request-id']);
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final list = decoded is List ? decoded : (decoded is Map ? decoded['items'] : null);
    if (list is! List) {
      throw const FormatException('Phản hồi tìm địa chỉ không hợp lệ.');
    }
    return [
      for (final raw in list)
        if (raw is Map)
          PlaceSuggestion(
            refId: (raw['ref_id'] ?? raw['refId'] ?? '').toString(),
            name: (raw['name'] ?? raw['display'] ?? '').toString(),
            address: (raw['address'] ?? raw['display'] ?? '').toString(),
            source: MapRouteSource.live,
          ),
    ];
  }

  @override
  Future<PlaceLocation> getPlace(String refId) async {
    final uri = _baseUrl.resolve('api/v1/maps/place').replace(queryParameters: {'ref_id': refId});
    final response = await _client.get(uri).timeout(timeout);
    _log('GET', '/api/v1/maps/place', response);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: response.headers['x-request-id']);
    }
    final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final lat = (json['lat'] ?? json['latitude'] as num).toDouble();
    final lng = (json['lng'] ?? json['longitude'] as num).toDouble();
    return PlaceLocation(
      refId: refId,
      name: (json['name'] ?? json['display'] ?? refId).toString(),
      address: (json['address'] ?? json['display'] ?? '').toString(),
      point: GeoPoint(latitude: lat, longitude: lng),
      source: MapRouteSource.live,
    );
  }

  @override
  Future<PlannedRoute> planRoute({
    required GeoPoint origin,
    required PlaceLocation destination,
    required String dataMode,
    List<GeoPoint>? via,
  }) async {
    final uri = _baseUrl.resolve('api/v1/maps/route');
    final payload = <String, Object?>{
      'vehicle': 'motorcycle',
      'points_encoded': false,
      'origin': origin.toApiJson(),
      'destination': destination.point.toApiJson(),
    };
    if (via != null && via.isNotEmpty) {
      payload['via'] = [for (final p in via) p.toApiJson()];
    }
    final body = jsonEncode(payload);
    final response = await _client
        .post(uri, headers: {'Content-Type': 'application/json'}, body: body)
        .timeout(timeout);
    _log('POST', '/api/v1/maps/route', response);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, requestId: response.headers['x-request-id']);
    }
    final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    _revisionCounter++;
    final rev = (json['route_revision'] as String?) ??
        'live-${DateTime.now().toUtc().millisecondsSinceEpoch}-$_revisionCounter';
    return RouteConverter.fromRouteV4Json(
      json,
      routeRevision: rev,
      destination: destination,
      dataMode: dataMode,
    );
  }

  void _log(String method, String path, http.Response response) {
    diagnostics?.record(DiagnosticEvent(
      timestamp: DateTime.now().toUtc(),
      method: method,
      path: path,
      statusCode: response.statusCode,
      requestId: response.headers['x-request-id'],
      serverRevision: response.headers['x-streeteye-revision'],
    ));
  }

  @override
  void dispose() => _client.close();
}
