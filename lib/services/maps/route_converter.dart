import '../radar/geofence_engine.dart';
import 'map_models.dart';

/// Converts Route v4 responses (`points_encoded=false`, GeoJSON `[lng, lat]`)
/// into [PlannedRoute] and StreetEye `Maneuver` objects with adjacent-segment bearings.
abstract final class RouteConverter {
  /// Parses a VietMap/GraphHopper Route v4 JSON payload into [PlannedRoute].
  ///
  /// Expects `paths[0].points.coordinates` as `[[lng, lat], ...]` and optional
  /// `paths[0].instructions` with `interval`, `text`, `distance`, `street_name`.
  static PlannedRoute fromRouteV4Json(
    Map<String, dynamic> json, {
    required String routeRevision,
    required PlaceLocation destination,
    required String dataMode,
    MapRouteSource source = MapRouteSource.live,
  }) {
    final paths = json['paths'];
    if (paths is! List || paths.isEmpty || paths.first is! Map) {
      throw const FormatException('Không tìm thấy tuyến đường trong phản hồi bản đồ.');
    }
    final path = Map<String, dynamic>.from(paths.first as Map);
    final points = path['points'];
    final rawCoords = points is Map ? points['coordinates'] : null;
    if (rawCoords is! List || rawCoords.length < 2) {
      throw const FormatException('Tuyến đường thiếu tọa độ GeoJSON hợp lệ.');
    }

    final coordinates = <List<double>>[
      for (final pair in rawCoords)
        if (pair is List && pair.length >= 2)
          [(pair[0] as num).toDouble(), (pair[1] as num).toDouble()],
    ];
    if (coordinates.length < 2) {
      throw const FormatException('Tuyến đường cần ít nhất 2 điểm tọa độ.');
    }

    final distanceMeters = (path['distance'] as num?)?.toDouble() ?? _totalDistance(coordinates);
    // GraphHopper/VietMap Route v4 returns `time` in milliseconds.
    final timeMs = (path['time'] as num?)?.toDouble();
    final durationSeconds = timeMs != null
        ? (timeMs / 1000).round()
        : (distanceMeters / 8.33).round(); // ~30 km/h fallback estimate

    final rawInstructions = path['instructions'];
    final maneuvers = <RouteManeuver>[];
    if (rawInstructions is List) {
      for (var i = 0; i < rawInstructions.length; i++) {
        final raw = rawInstructions[i];
        if (raw is! Map) continue;
        final interval = raw['interval'];
        final vertexIndex = (interval is List && interval.isNotEmpty && interval.first is num)
            ? (interval.first as num).toInt().clamp(0, coordinates.length - 1)
            : 0;
        final location = GeoPoint.fromGeoJson(coordinates[vertexIndex]);
        final approach = _bearingBefore(coordinates, vertexIndex);
        final exit = _bearingAfter(coordinates, vertexIndex);
        final text = (raw['text'] as String?)?.trim();
        final street = (raw['street_name'] as String?)?.trim();
        maneuvers.add(RouteManeuver(
          maneuverId: 'm-${i + 1}',
          location: location,
          approachBearing: approach,
          exitBearing: exit,
          distanceMeters: (raw['distance'] as num?)?.toDouble(),
          streetName: street != null && street.isNotEmpty ? street : null,
          sign: (raw['sign'] as num?)?.toInt(),
          instructionVi: (text != null && text.isNotEmpty)
              ? text
              : (street != null && street.isNotEmpty ? 'Đi theo $street' : 'Tiếp tục đi thẳng'),
        ));
      }
    }

    return PlannedRoute(
      routeRevision: routeRevision,
      origin: GeoPoint.fromGeoJson(coordinates.first),
      destination: destination,
      coordinates: coordinates,
      maneuvers: maneuvers,
      distanceMeters: distanceMeters,
      durationSeconds: durationSeconds,
      source: source,
      dataMode: dataMode,
    );
  }

  /// Normalizes any bearing to `[0, 360)`. Returns null for non-finite inputs.
  static double? normalizeBearing(double? bearing) {
    if (bearing == null || !bearing.isFinite) return null;
    final norm = ((bearing % 360) + 360) % 360;
    return norm >= 360 ? 0.0 : norm;
  }

  /// Computes incoming bearing using the nearest distinct previous coordinate.
  static double? _bearingBefore(List<List<double>> coords, int index) {
    final target = coords[index];
    for (var i = index - 1; i >= 0; i--) {
      final prev = coords[i];
      if (GeofenceEngine.haversineMeters(prev[1], prev[0], target[1], target[0]) >= 0.5) {
        return normalizeBearing(
          GeofenceEngine.bearingDegrees(prev[1], prev[0], target[1], target[0]),
        );
      }
    }
    return null;
  }

  /// Computes outgoing bearing using the nearest distinct next coordinate.
  static double? _bearingAfter(List<List<double>> coords, int index) {
    final origin = coords[index];
    for (var i = index + 1; i < coords.length; i++) {
      final next = coords[i];
      if (GeofenceEngine.haversineMeters(origin[1], origin[0], next[1], next[0]) >= 0.5) {
        return normalizeBearing(
          GeofenceEngine.bearingDegrees(origin[1], origin[0], next[1], next[0]),
        );
      }
    }
    return null;
  }

  static double _totalDistance(List<List<double>> coords) {
    var total = 0.0;
    for (var i = 1; i < coords.length; i++) {
      final prev = coords[i - 1];
      final curr = coords[i];
      total += GeofenceEngine.haversineMeters(prev[1], prev[0], curr[1], curr[0]);
    }
    return total;
  }
}
