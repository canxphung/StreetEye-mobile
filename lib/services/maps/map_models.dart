import '../offline/route_snapshot.dart';

/// Latitude/longitude pair used across map, navigation, and reporting layers.
/// Note: GeoJSON wire arrays use `[longitude, latitude]`.
class GeoPoint {
  const GeoPoint({required this.latitude, required this.longitude});

  final double latitude;
  final double longitude;

  List<double> toGeoJson() => [longitude, latitude];

  Map<String, double> toApiJson() => {
        'latitude': latitude,
        'longitude': longitude,
      };

  factory GeoPoint.fromGeoJson(List<dynamic> pair) => GeoPoint(
        longitude: (pair[0] as num).toDouble(),
        latitude: (pair[1] as num).toDouble(),
      );

  factory GeoPoint.fromApiJson(Map<String, dynamic> json) => GeoPoint(
        latitude: (json['latitude'] as num).toDouble(),
        longitude: (json['longitude'] as num).toDouble(),
      );

  @override
  bool operator ==(Object other) =>
      other is GeoPoint && other.latitude == latitude && other.longitude == longitude;

  @override
  int get hashCode => Object.hash(latitude, longitude);
}

/// Identifies whether a place or route came from bundled sample data or a live API.
enum MapRouteSource {
  sample('Tuyến mẫu'),
  live('VietMap qua backend');

  const MapRouteSource(this.labelVi);
  final String labelVi;
}

/// Map tile readiness, tracked separately from network connectivity and snapshot expiry.
enum MapTileStatus {
  sampleFallback('Bản đồ mẫu · chưa cấu hình tile VietMap'),
  ready('Bản đồ trực tuyến'),
  unavailable('Không tải được nền bản đồ');

  const MapTileStatus(this.labelVi);
  final String labelVi;
}

/// One autocomplete suggestion shown in C1 destination search.
class PlaceSuggestion {
  const PlaceSuggestion({
    required this.refId,
    required this.name,
    required this.address,
    required this.source,
    this.regionHint,
  });

  final String refId;
  final String name;
  final String address;
  final MapRouteSource source;
  final String? regionHint;
}

/// Resolved destination with coordinates, returned from C1 to C2.
class PlaceLocation {
  const PlaceLocation({
    required this.refId,
    required this.name,
    required this.address,
    required this.point,
    required this.source,
    this.regionHint,
  });

  final String refId;
  final String name;
  final String address;
  final GeoPoint point;
  final MapRouteSource source;
  final String? regionHint;
}

/// Provider turn maneuver aligned with the backend `Maneuver` schema plus text fallback.
class RouteManeuver {
  const RouteManeuver({
    required this.maneuverId,
    required this.location,
    required this.instructionVi,
    this.approachBearing,
    this.exitBearing,
    this.distanceMeters,
    this.streetName,
  });

  final String maneuverId;
  final GeoPoint location;
  final String instructionVi;
  final double? approachBearing;
  final double? exitBearing;
  final double? distanceMeters;
  final String? streetName;

  Map<String, dynamic> toApiJson() => {
        'maneuver_id': maneuverId,
        'location': location.toApiJson(),
        if (approachBearing != null) 'approach_bearing': _normalizeBearing(approachBearing!),
        if (exitBearing != null) 'exit_bearing': _normalizeBearing(exitBearing!),
      };

  static double _normalizeBearing(double b) => ((b % 360) + 360) % 360;
}

/// Complete planned motorcycle route ready for C2 preview and C3 navigation.
class PlannedRoute {
  const PlannedRoute({
    required this.routeRevision,
    required this.origin,
    required this.destination,
    required this.coordinates,
    required this.maneuvers,
    required this.distanceMeters,
    required this.durationSeconds,
    required this.source,
    this.dataMode = 'demo',
  });

  final String routeRevision;
  final GeoPoint origin;
  final PlaceLocation destination;

  /// `[longitude, latitude]` pairs in travel order (matches GeoJSON LineString).
  final List<List<double>> coordinates;
  final List<RouteManeuver> maneuvers;
  final double distanceMeters;
  final int durationSeconds;
  final MapRouteSource source;
  final String dataMode;

  List<GeoPoint> get points => [for (final c in coordinates) GeoPoint.fromGeoJson(c)];

  /// Converts into the exact request body expected by `POST /api/v1/route-snapshots`.
  RouteRequest toRouteRequest() => RouteRequest(
        routeRevision: routeRevision,
        dataMode: dataMode,
        coordinates: coordinates,
        maneuvers: [for (final m in maneuvers) m.toApiJson()],
      );
}
