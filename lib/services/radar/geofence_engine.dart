import 'dart:math';
import 'radar_models.dart';

class GeofenceEngine {
  final Set<String> _alertedHazards = {};
  final Set<String> _activeTurns = {};

  /// Call this on every GPS update.
  /// Returns hazards to speak and emits turn events for P1.
  List<HazardPoint> evaluate({
    required double userLat,
    required double userLng,
    required double userHeading, // degrees 0-360
    required List<HazardPoint> hazards,
    required List<TurnCuePoint> turnCues,
    required void Function(TurnCuePoint cue) onApproachingTurn,
    required void Function(String maneuverId) onPassedTurn,
    double alertDistanceMeters = 100.0,
  }) {
    final List<HazardPoint> toAlert = [];
    final resetDistance = alertDistanceMeters + 50.0;

    // 1. Evaluate Hazards (default 100m ahead)
    for (final h in hazards) {
      if (!h.alertEligible) continue;

      final dist = haversineMeters(userLat, userLng, h.lat, h.lng);

      // Reset cooldown once user moves well past the alert zone
      if (dist > resetDistance) {
        _alertedHazards.remove(h.id);
        continue;
      }

      if (dist <= alertDistanceMeters && !_alertedHazards.contains(h.id)) {
        final targetBearing = bearingDegrees(userLat, userLng, h.lat, h.lng);
        final angleDiff = angularDifference(userHeading, targetBearing);

        // Only alert if hazard is ahead (within ±45° of travel direction)
        if (angleDiff <= 45.0) {
          _alertedHazards.add(h.id);
          toAlert.add(h);
        }
      }
    }

    // 2. Evaluate Turn Cues for P1's Landmark Card
    for (final t in turnCues) {
      final dist = haversineMeters(userLat, userLng, t.lat, t.lng);
      final targetBearing = bearingDegrees(userLat, userLng, t.lat, t.lng);
      final angleToTurn = angularDifference(userHeading, targetBearing);
      final approachDiff = angularDifference(userHeading, t.approachBearing);

      final isApproaching = dist <= 100 &&
          dist > 15 &&
          angleToTurn <= 45.0 &&
          approachDiff <= t.bearingToleranceDeg;

      if (isApproaching && !_activeTurns.contains(t.maneuverId)) {
        _activeTurns.add(t.maneuverId);
        onApproachingTurn(t);
      } else if (_activeTurns.contains(t.maneuverId) && (dist < 15 || angleToTurn > 100)) {
        // Passed the turn
        _activeTurns.remove(t.maneuverId);
        onPassedTurn(t.maneuverId);
      }
    }

    return toAlert;
  }

  static double haversineMeters(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = _rad(lat2 - lat1);
    final dLon = _rad(lon2 - lon1);
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(_rad(lat1)) * cos(_rad(lat2)) * sin(dLon / 2) * sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  static double bearingDegrees(double lat1, double lon1, double lat2, double lon2) {
    final y = sin(_rad(lon2 - lon1)) * cos(_rad(lat2));
    final x = cos(_rad(lat1)) * sin(_rad(lat2)) -
        sin(_rad(lat1)) * cos(_rad(lat2)) * cos(_rad(lon2 - lon1));
    return (atan2(y, x) * 180 / pi + 360) % 360;
  }

  static double angularDifference(double a, double b) {
    return ((a - b + 540) % 360 - 180).abs();
  }

  /// Shortest distance in meters from `(lat, lng)` to a polyline (used for C21 off-route detection).
  static double distanceToPolylineMeters(
    double lat,
    double lng,
    List<({double lat, double lng})> points,
  ) {
    if (points.isEmpty) return double.infinity;
    if (points.length == 1) {
      return haversineMeters(lat, lng, points.first.lat, points.first.lng);
    }
    var best = double.infinity;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1];
      final b = points[i];
      final d = distanceToSegmentMeters(lat, lng, a.lat, a.lng, b.lat, b.lng);
      if (d < best) best = d;
    }
    return best;
  }

  /// Distance in meters from `(lat, lng)` to segment `a -> b` via local tangent projection.
  static double distanceToSegmentMeters(
    double lat,
    double lng,
    double aLat,
    double aLng,
    double bLat,
    double bLng,
  ) {
    const metersPerLat = 111320.0;
    final metersPerLng = metersPerLat * cos(_rad(lat));
    final ax = (aLng - lng) * metersPerLng;
    final ay = (aLat - lat) * metersPerLat;
    final bx = (bLng - lng) * metersPerLng;
    final by = (bLat - lat) * metersPerLat;
    final dx = bx - ax;
    final dy = by - ay;
    final lenSq = dx * dx + dy * dy;
    if (lenSq == 0) return sqrt(ax * ax + ay * ay);
    final t = (-(ax * dx + ay * dy) / lenSq).clamp(0.0, 1.0);
    final px = ax + t * dx;
    final py = ay + t * dy;
    return sqrt(px * px + py * py);
  }

  static double _rad(double deg) => deg * pi / 180.0;
}
