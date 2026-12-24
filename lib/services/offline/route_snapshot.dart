import 'dart:convert';
import '../radar/geofence_engine.dart';
import '../radar/radar_models.dart';

/// Protocol limits returned by `GET /api/v1/config`.
class RouteLimits {
  const RouteLimits({
    this.maxRequestBytes = 1048576,
    this.maxRoutePoints = 2000,
    this.maxManeuvers = 200,
    this.maxRouteLengthM = 50000,
    this.maxSnapshotHazards = 500,
    this.maxSnapshotCues = 200,
    this.maxPageSize = 200,
    this.snapshotTtlSeconds = 1800,
  });

  factory RouteLimits.fromJson(Map<String, dynamic> json) => RouteLimits(
        maxRequestBytes: (json['max_request_bytes'] as num).toInt(),
        maxRoutePoints: (json['max_route_points'] as num).toInt(),
        maxManeuvers: (json['max_maneuvers'] as num).toInt(),
        maxRouteLengthM: (json['max_route_length_m'] as num).toInt(),
        maxSnapshotHazards: (json['max_snapshot_hazards'] as num).toInt(),
        maxSnapshotCues: (json['max_snapshot_cues'] as num).toInt(),
        maxPageSize: (json['max_page_size'] as num).toInt(),
        snapshotTtlSeconds: (json['snapshot_ttl_seconds'] as num).toInt(),
      );

  final int maxRequestBytes;
  final int maxRoutePoints;
  final int maxManeuvers;
  final int maxRouteLengthM;
  final int maxSnapshotHazards;
  final int maxSnapshotCues;
  final int maxPageSize;
  final int snapshotTtlSeconds;
}

/// Experimental client timing/accuracy thresholds returned by `GET /api/v1/config`.
class ExperimentalConfig {
  const ExperimentalConfig({
    this.maxAccuracyM = 30,
    this.futureClockSkewSeconds = 300,
    this.routeCorridorM = 50,
    this.quickFlagTimeoutSeconds = 4,
    this.verificationTimeoutSeconds = 5,
    this.reportTypeEditWindowSeconds = 1800,
  });

  factory ExperimentalConfig.fromJson(Map<String, dynamic> json) => ExperimentalConfig(
        maxAccuracyM: (json['max_accuracy_m'] as num).toDouble(),
        futureClockSkewSeconds: (json['future_clock_skew_seconds'] as num).toInt(),
        routeCorridorM: (json['route_corridor_m'] as num).toDouble(),
        quickFlagTimeoutSeconds: (json['quick_flag_timeout_seconds'] as num).toInt(),
        verificationTimeoutSeconds: (json['verification_timeout_seconds'] as num).toInt(),
        reportTypeEditWindowSeconds:
            (json['report_type_edit_window_seconds'] as num?)?.toInt() ?? 1800,
      );

  final double maxAccuracyM;
  final int futureClockSkewSeconds;
  final double routeCorridorM;
  final int quickFlagTimeoutSeconds;
  final int verificationTimeoutSeconds;
  final int reportTypeEditWindowSeconds;
}

/// Optional coverage polygon ring returned by `/config` when P5 enables C17.
class CoverageRegion {
  const CoverageRegion({required this.key, required this.ring});

  /// `[longitude, latitude]` vertices of the outer ring.
  final String key;
  final List<List<double>> ring;

  bool contains(double lat, double lng) {
    if (ring.length < 3) return false;
    var inside = false;
    for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
      final xi = ring[i][0], yi = ring[i][1];
      final xj = ring[j][0], yj = ring[j][1];
      final intersects = ((yi > lat) != (yj > lat)) &&
          (lng < (xj - xi) * (lat - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) + xi);
      if (intersects) inside = !inside;
    }
    return inside;
  }

  static List<CoverageRegion> parseList(Object? raw) {
    if (raw is! List) return const [];
    final out = <CoverageRegion>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final boundary = item['boundary'];
      final coords = boundary is Map ? boundary['coordinates'] : null;
      if (coords is List && coords.isNotEmpty && coords.first is List) {
        final ring = <List<double>>[
          for (final pt in coords.first as List)
            if (pt is List && pt.length >= 2)
              [(pt[0] as num).toDouble(), (pt[1] as num).toDouble()],
        ];
        if (ring.length >= 3) {
          out.add(CoverageRegion(key: (item['key'] ?? '').toString(), ring: ring));
        }
      }
    }
    return out;
  }
}

/// Payload of `GET /api/v1/config`.
class ClientConfig {
  const ClientConfig({
    this.apiVersion = 'v1',
    this.policyVersion = 'default',
    this.confidencePolicyStatus = 'draft',
    this.limits = const RouteLimits(),
    this.experimental = const ExperimentalConfig(),
    this.coverageRegions = const [],
  });

  factory ClientConfig.fromJson(Object? payload) {
    try {
      final json = payload as Map<String, dynamic>;
      return ClientConfig(
        apiVersion: json['api_version'] as String,
        policyVersion: json['policy_version'] as String,
        confidencePolicyStatus: json['confidence_policy_status'] as String,
        limits: RouteLimits.fromJson(json['limits'] as Map<String, dynamic>),
        experimental: ExperimentalConfig.fromJson(json['experimental'] as Map<String, dynamic>),
        coverageRegions: CoverageRegion.parseList(json['coverage_regions']),
      );
    } on TypeError catch (e) {
      throw FormatException('Unexpected config format: $e');
    } on NoSuchMethodError catch (e) {
      throw FormatException('Unexpected config format: $e');
    }
  }

  final String apiVersion;
  final String policyVersion;
  final String confidencePolicyStatus;
  final RouteLimits limits;
  final ExperimentalConfig experimental;
  final List<CoverageRegion> coverageRegions;

  /// Returns false only when coverage polygons are configured and the point lies outside all.
  bool isPointCovered(double lat, double lng) {
    if (coverageRegions.isEmpty) return true;
    return coverageRegions.any((r) => r.contains(lat, lng));
  }
}

/// Body of `POST /api/v1/route-snapshots`. The route itself comes from the map (P1).
class RouteRequest {
  const RouteRequest({
    required this.routeRevision,
    required this.coordinates,
    this.maneuvers = const [],
    this.dataMode = 'demo',
  });

  /// Must change whenever the geometry changes.
  final String routeRevision;

  /// `[longitude, latitude]` pairs, in travel order.
  final List<List<double>> coordinates;

  /// `maneuver_id`, `location`, `approach_bearing`, `exit_bearing` as in the API.
  final List<Map<String, dynamic>> maneuvers;
  final String dataMode;

  bool isSameRoute(RouteRequest other) =>
      routeRevision == other.routeRevision && dataMode == other.dataMode;

  /// Total route distance in meters computed from [coordinates].
  double get lengthMeters {
    var total = 0.0;
    for (var i = 1; i < coordinates.length; i++) {
      final prev = coordinates[i - 1];
      final curr = coordinates[i];
      total += GeofenceEngine.haversineMeters(prev[1], prev[0], curr[1], curr[0]);
    }
    return total;
  }

  /// Validates the request against [limits] before hitting the server.
  /// Throws [FormatException] with a human-readable Vietnamese reason on failure.
  void validateLimits(RouteLimits limits) {
    if (coordinates.length < 2) {
      throw const FormatException('Tuyến đường cần ít nhất 2 điểm tọa độ.');
    }
    if (coordinates.length > limits.maxRoutePoints) {
      throw FormatException(
        'Tuyến quá dài (${coordinates.length} điểm, tối đa ${limits.maxRoutePoints}).',
      );
    }
    if (maneuvers.length > limits.maxManeuvers) {
      throw FormatException(
        'Quá nhiều mốc rẽ (${maneuvers.length}, tối đa ${limits.maxManeuvers}).',
      );
    }
    final meters = lengthMeters;
    if (meters > limits.maxRouteLengthM) {
      throw FormatException(
        'Tuyến vượt giới hạn ${(limits.maxRouteLengthM / 1000).toStringAsFixed(0)} km.',
      );
    }
    final bytes = utf8.encode(jsonEncode(toJson())).length;
    if (bytes > limits.maxRequestBytes) {
      throw FormatException(
        'Dữ liệu tuyến vượt giới hạn kích thước ($bytes / ${limits.maxRequestBytes} byte).',
      );
    }
  }

  Map<String, dynamic> toJson() => {
        'data_mode': dataMode,
        'route_revision': routeRevision,
        'offline': true,
        'geometry': {'type': 'LineString', 'coordinates': coordinates},
        'maneuvers': maneuvers,
      };

  factory RouteRequest.fromJson(Map<String, dynamic> json) => RouteRequest(
        routeRevision: json['route_revision'] as String,
        dataMode: json['data_mode'] as String,
        coordinates: [
          for (final point in json['geometry']['coordinates'] as List)
            [for (final value in point as List) (value as num).toDouble()],
        ],
        maneuvers: [
          for (final m in json['maneuvers'] as List) Map<String, dynamic>.from(m as Map),
        ],
      );
}

/// Every hazard and turn cue along one route, as returned by the server.
class RouteSnapshot {
  RouteSnapshot._({
    required this.json,
    required this.routeRevision,
    required this.dataMode,
    required this.generatedAt,
    required this.expiresAt,
    required this.hazards,
    required this.turnCues,
    this.covered,
  });

  /// Original payload, stored as is so the cache never loses a field.
  final Map<String, dynamic> json;
  final String routeRevision;
  final String dataMode;
  final DateTime generatedAt;
  final DateTime expiresAt;
  final List<HazardPoint> hazards;
  final List<TurnCuePoint> turnCues;

  /// Optional coverage flag for C17 once the backend includes it in snapshots.
  final bool? covered;

  bool isFor(RouteRequest request) =>
      routeRevision == request.routeRevision && dataMode == request.dataMode;

  /// Throws [FormatException] unless the payload is a complete, readable snapshot.
  factory RouteSnapshot.fromJson(Object? payload) {
    try {
      final json = payload as Map<String, dynamic>;
      if (json['complete'] != true) throw const FormatException('Incomplete snapshot');
      return RouteSnapshot._(
        json: json,
        routeRevision: json['route_revision'] as String,
        dataMode: json['data_mode'] as String,
        generatedAt: DateTime.parse(json['generated_at'] as String),
        expiresAt: DateTime.parse(json['expires_at'] as String),
        hazards: [
          for (final h in json['hazards'] as List)
            HazardPoint.fromJson(h as Map<String, dynamic>),
        ],
        turnCues: [
          for (final c in json['turn_cues'] as List)
            TurnCuePoint.fromJson(c as Map<String, dynamic>),
        ],
        covered: json['covered'] is bool ? json['covered'] as bool : null,
      );
    } on TypeError catch (e) {
      throw FormatException('Unexpected snapshot format: $e');
    } on NoSuchMethodError catch (e) {
      throw FormatException('Unexpected snapshot format: $e');
    }
  }
}

/// A snapshot together with the request that produced it and when it arrived.
class CachedRoute {
  CachedRoute({
    required this.request,
    required this.snapshot,
    required this.receivedAt,
    this.tripId,
  });

  final RouteRequest request;
  final RouteSnapshot snapshot;

  /// Phone clock at the moment the snapshot arrived.
  final DateTime receivedAt;

  /// Local trip identifier so bumps recorded before and after a restart stay grouped.
  final String? tripId;

  /// Expiry times use the server clock. Counting from [receivedAt] keeps them right
  /// on phones whose own clock is wrong.
  DateTime serverTime(DateTime phoneNow) =>
      snapshot.generatedAt.add(phoneNow.difference(receivedAt));

  Duration remaining(DateTime phoneNow) =>
      snapshot.expiresAt.difference(serverTime(phoneNow));

  bool isExpired(DateTime phoneNow) => remaining(phoneNow) <= Duration.zero;

  /// A hazard is usable until it or the snapshot expires, whichever comes first.
  List<HazardPoint> liveHazards(DateTime phoneNow) {
    if (isExpired(phoneNow)) return const [];
    final now = serverTime(phoneNow);
    return [
      for (final h in snapshot.hazards)
        if (h.expiresAt == null || now.isBefore(h.expiresAt!)) h,
    ];
  }

  List<TurnCuePoint> liveTurnCues(DateTime phoneNow) =>
      isExpired(phoneNow) ? const [] : snapshot.turnCues;
}
