import 'map_models.dart';

/// Shared map interface so C1–E1 never depend on a specific map SDK.
abstract interface class MapService {
  MapRouteSource get source;
  MapTileStatus get tileStatus;

  /// Searches Vietnamese destinations matching [query].
  Future<List<PlaceSuggestion>> searchPlaces(String query);

  /// Resolves a suggestion's `refId` into coordinates.
  Future<PlaceLocation> getPlace(String refId);

  /// Plans a motorcycle route from [origin] to [destination].
  ///
  /// Optional [via] holds intermediate waypoints (for C11/C16 flood detour once
  /// the backend proxy accepts `via`).
  Future<PlannedRoute> planRoute({
    required GeoPoint origin,
    required PlaceLocation destination,
    required String dataMode,
    List<GeoPoint>? via,
  });

  void dispose();
}
