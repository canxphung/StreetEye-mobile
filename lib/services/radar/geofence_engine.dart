import 'dart:math';
import 'radar_models.dart';

class GeofenceEngine {
  static const double _hazardReachMeters = 20.0;
  static const double _hazardPassMaxMeters = 35.0;

  final Set<String> _alertedHazards = {};
  final Set<String> _reachedHazards = {};
  final Set<String> _passedHazards = {};
  final Set<String> _activeTurns = {};

  /// Clears all trip state so a new trip alerts and verifies hazards/turns fresh.
  /// Call in NavigationController.startNavigation(), NOT on mid-trip reroutes.
  void reset() {
    _alertedHazards.clear();
    _reachedHazards.clear();
    _passedHazards.clear();
    _activeTurns.clear();
  }

  /// Call this on every GPS update.
  /// Returns hazards to speak, emits turn events for P1, and emits
  /// [onPassedHazard] right after the rider actually passes an alerted hazard.
  List<HazardPoint> evaluate({
    required double userLat,
    required double userLng,
    required double userHeading, // degrees 0-360
    required List<HazardPoint> hazards,
    required List<TurnCuePoint> turnCues,
    required void Function(TurnCuePoint cue) onApproachingTurn,
    required void Function(String maneuverId) onPassedTurn,
    void Function(HazardPoint hazard)? onPassedHazard,
  }) {
    final List<HazardPoint> toAlert = [];

    // 1. Evaluate Hazards (50m - 100m ahead) & Post-pass Verification
    for (final h in hazards) {
      if (!h.alertEligible) continue;

      final dist = haversineMeters(userLat, userLng, h.lat, h.lng);

      // Reset cooldown and pass tracking once user is > 150m away
      if (dist > 150) {
        _alertedHazards.remove(h.id);
        _reachedHazards.remove(h.id);
        _passedHazards.remove(h.id);
        continue;
      }

      final targetBearing = bearingDegrees(userLat, userLng, h.lat, h.lng);
      final angleDiff = angularDifference(userHeading, targetBearing);

      if (dist <= 100 && !_alertedHazards.contains(h.id)) {
        // Only alert if hazard is ahead (within ±45° of travel direction)
        if (angleDiff <= 45.0) {
          _alertedHazards.add(h.id);
          toAlert.add(h);
        }
      }

      // Only trigger post-pass verification after the rider actually reaches
      // the hazard (<= 20m) and moves past it (behind rider, within 35m).
      if (_alertedHazards.contains(h.id) && !_passedHazards.contains(h.id)) {
        if (dist <= _hazardReachMeters) {
          _reachedHazards.add(h.id);
        }
        if (_reachedHazards.contains(h.id) &&
            angleDiff > 90.0 &&
            dist <= _hazardPassMaxMeters) {
          _passedHazards.add(h.id);
          onPassedHazard?.call(h);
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

  static double _rad(double deg) => deg * pi / 180.0;
}
