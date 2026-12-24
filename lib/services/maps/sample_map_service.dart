import '../radar/geofence_engine.dart';
import 'map_models.dart';
import 'map_service.dart';

/// Bundled sample destinations and routes matching `StreetEye-server/backend/data/demo.json`.
///
/// Used while VietMap keys and backend map proxy endpoints are pending, and in
/// deterministic automated tests. Always labeled as [MapRouteSource.sample].
class SampleMapService implements MapService {
  SampleMapService({this.revisionSuffix = '1'});

  final String revisionSuffix;

  static const dhqgOrigin = GeoPoint(latitude: 10.880, longitude: 106.798);
  static const q10Origin = GeoPoint(latitude: 10.770, longitude: 106.658);

  static const dhqgDestination = PlaceLocation(
    refId: 'sample-dhqg',
    name: 'ĐHQG TP.HCM (tuyến mẫu)',
    address: 'Khu đô thị ĐHQG · demo.json (dhqg)',
    point: GeoPoint(latitude: 10.882, longitude: 106.800),
    source: MapRouteSource.sample,
    regionHint: 'dhqg',
  );

  static const q10Destination = PlaceLocation(
    refId: 'sample-q10',
    name: 'Quận 10 (tuyến mẫu)',
    address: 'Khu vực Quận 10 · demo.json (q10)',
    point: GeoPoint(latitude: 10.772, longitude: 106.660),
    source: MapRouteSource.sample,
    regionHint: 'q10',
  );

  /// Outside both pilot polygons so testers can trigger K03 `OUTSIDE_PILOT` (HTTP 422).
  static const outsidePilotDestination = PlaceLocation(
    refId: 'sample-outside-pilot',
    name: 'Chợ Bến Thành (ngoài vùng demo)',
    address: 'Quận 1 · dùng để kiểm thử lỗi OUTSIDE_PILOT',
    point: GeoPoint(latitude: 10.7725, longitude: 106.6980),
    source: MapRouteSource.sample,
    regionHint: 'outside',
  );

  static const List<PlaceLocation> allPlaces = [
    dhqgDestination,
    q10Destination,
    outsidePilotDestination,
  ];

  @override
  MapRouteSource get source => MapRouteSource.sample;

  @override
  MapTileStatus get tileStatus => MapTileStatus.sampleFallback;

  @override
  Future<List<PlaceSuggestion>> searchPlaces(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final q = _fold(trimmed);
    return [
      for (final place in allPlaces)
        if (_fold('${place.name} ${place.address} ${place.regionHint ?? ''}').contains(q))
          PlaceSuggestion(
            refId: place.refId,
            name: place.name,
            address: place.address,
            source: MapRouteSource.sample,
            regionHint: place.regionHint,
          ),
    ];
  }

  @override
  Future<PlaceLocation> getPlace(String refId) async {
    for (final place in allPlaces) {
      if (place.refId == refId) return place;
    }
    throw FormatException('Không tìm thấy điểm mẫu "$refId".');
  }

  @override
  Future<PlannedRoute> planRoute({
    required GeoPoint origin,
    required PlaceLocation destination,
    required String dataMode,
    List<GeoPoint>? via,
  }) async {
    if (destination.refId == dhqgDestination.refId) {
      return _buildDemoRoute(
        routeRevision: 'demo-dhqg-$revisionSuffix',
        destination: dhqgDestination,
        coordinates: const [
          [106.798, 10.880],
          [106.800, 10.880],
          [106.800, 10.882],
        ],
        turnPoint: const GeoPoint(latitude: 10.880, longitude: 106.800),
        turnInstruction: 'Rẽ trái tại mốc minh họa ĐHQG',
        dataMode: dataMode,
      );
    }

    if (destination.refId == q10Destination.refId) {
      return _buildDemoRoute(
        routeRevision: 'demo-q10-$revisionSuffix',
        destination: q10Destination,
        coordinates: const [
          [106.658, 10.770],
          [106.660, 10.770],
          [106.660, 10.772],
        ],
        turnPoint: const GeoPoint(latitude: 10.770, longitude: 106.660),
        turnInstruction: 'Rẽ trái tại mốc minh họa Quận 10',
        dataMode: dataMode,
      );
    }

    // Outside-pilot straight sample line for K03 testing.
    final coords = [
      origin.toGeoJson(),
      destination.point.toGeoJson(),
    ];
    final dist = GeofenceEngine.haversineMeters(
      origin.latitude,
      origin.longitude,
      destination.point.latitude,
      destination.point.longitude,
    );
    return PlannedRoute(
      routeRevision: 'demo-outside-$revisionSuffix',
      origin: origin,
      destination: destination,
      coordinates: coords,
      maneuvers: [
        RouteManeuver(
          maneuverId: 'm-outside-1',
          location: destination.point,
          instructionVi: 'Đi tới ${destination.name}',
          approachBearing: GeofenceEngine.bearingDegrees(
            origin.latitude,
            origin.longitude,
            destination.point.latitude,
            destination.point.longitude,
          ),
          distanceMeters: dist,
        ),
      ],
      distanceMeters: dist,
      durationSeconds: (dist / 8.33).round().clamp(30, 36000),
      source: MapRouteSource.sample,
      dataMode: dataMode,
    );
  }

  PlannedRoute _buildDemoRoute({
    required String routeRevision,
    required PlaceLocation destination,
    required List<List<double>> coordinates,
    required GeoPoint turnPoint,
    required String turnInstruction,
    required String dataMode,
  }) {
    var total = 0.0;
    for (var i = 1; i < coordinates.length; i++) {
      final prev = coordinates[i - 1];
      final curr = coordinates[i];
      total += GeofenceEngine.haversineMeters(prev[1], prev[0], curr[1], curr[0]);
    }
    return PlannedRoute(
      routeRevision: routeRevision,
      origin: GeoPoint.fromGeoJson(coordinates.first),
      destination: destination,
      coordinates: coordinates,
      maneuvers: [
        RouteManeuver(
          maneuverId: 'turn-1',
          location: turnPoint,
          approachBearing: 90,
          exitBearing: 0,
          instructionVi: turnInstruction,
          distanceMeters: total / 2,
        ),
      ],
      distanceMeters: total,
      durationSeconds: (total / 8.33).round().clamp(60, 3600),
      source: MapRouteSource.sample,
      dataMode: dataMode,
    );
  }

  /// Strips Vietnamese diacritics for forgiving local search matching.
  static String _fold(String input) {
    final lower = input.toLowerCase();
    const map = {
      'à': 'a', 'á': 'a', 'ạ': 'a', 'ả': 'a', 'ã': 'a',
      'â': 'a', 'ầ': 'a', 'ấ': 'a', 'ậ': 'a', 'ẩ': 'a', 'ẫ': 'a',
      'ă': 'a', 'ằ': 'a', 'ắ': 'a', 'ặ': 'a', 'ẳ': 'a', 'ẵ': 'a',
      'è': 'e', 'é': 'e', 'ẹ': 'e', 'ẻ': 'e', 'ẽ': 'e',
      'ê': 'e', 'ề': 'e', 'ế': 'e', 'ệ': 'e', 'ể': 'e', 'ễ': 'e',
      'ì': 'i', 'í': 'i', 'ị': 'i', 'ỉ': 'i', 'ĩ': 'i',
      'ò': 'o', 'ó': 'o', 'ọ': 'o', 'ỏ': 'o', 'õ': 'o',
      'ô': 'o', 'ồ': 'o', 'ố': 'o', 'ộ': 'o', 'ổ': 'o', 'ỗ': 'o',
      'ơ': 'o', 'ờ': 'o', 'ớ': 'o', 'ợ': 'o', 'ở': 'o', 'ỡ': 'o',
      'ù': 'u', 'ú': 'u', 'ụ': 'u', 'ủ': 'u', 'ũ': 'u',
      'ư': 'u', 'ừ': 'u', 'ứ': 'u', 'ự': 'u', 'ử': 'u', 'ữ': 'u',
      'ỳ': 'y', 'ý': 'y', 'ỵ': 'y', 'ỷ': 'y', 'ỹ': 'y',
      'đ': 'd',
    };
    final buffer = StringBuffer();
    for (final rune in lower.runes) {
      final ch = String.fromCharCode(rune);
      buffer.write(map[ch] ?? ch);
    }
    return buffer.toString();
  }

  @override
  void dispose() {}
}
