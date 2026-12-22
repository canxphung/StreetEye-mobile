import 'dart:math' as math;

import '../../services/maps/map_models.dart';
import '../../services/radar/radar_models.dart';

/// Helper for C11/C16 flood-detour waypoint calculation.
///
/// VietMap Route v4 supports intermediate `point` waypoints (verified live on
/// 2026-12-23: adding a via point detoured the `bk` route from 1,293 m to
/// 2,652 m within 48.5 m of the waypoint). Once P5 exposes `via` on
/// `POST /api/v1/maps/route`, pass the returned point to `planRoute(via: [...])`.
GeoPoint? computeDetourViaPoint(
  HazardPoint flood,
  List<GeoPoint> routePoints, {
  double offsetMeters = 180.0,
}) {
  if (routePoints.length < 2) return null;
  var bestIndex = 0;
  var bestDistSq = double.infinity;
  for (var i = 0; i < routePoints.length; i++) {
    final p = routePoints[i];
    final dx = p.longitude - flood.lng;
    final dy = p.latitude - flood.lat;
    final dSq = dx * dx + dy * dy;
    if (dSq < bestDistSq) {
      bestDistSq = dSq;
      bestIndex = i;
    }
  }
  final prev = routePoints[bestIndex > 0 ? bestIndex - 1 : 0];
  final next = routePoints[bestIndex < routePoints.length - 1 ? bestIndex + 1 : routePoints.length - 1];
  const metersPerLat = 111320.0;
  final metersPerLng = metersPerLat * math.cos(flood.lat * math.pi / 180.0);
  final dx = (next.longitude - prev.longitude) * metersPerLng;
  final dy = (next.latitude - prev.latitude) * metersPerLat;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 1e-3) return null;
  // Perpendicular vector rotated 90° to the travel direction.
  final nx = -dy / len;
  final ny = dx / len;
  return GeoPoint(
    latitude: flood.lat + (ny * offsetMeters) / metersPerLat,
    longitude: flood.lng + (nx * offsetMeters) / metersPerLng,
  );
}
