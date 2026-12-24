import 'dart:math' as math;

import '../../services/radar/radar_models.dart';

/// A single pin or a group of pins whose screen centers are closer than 48 px (B14).
class HazardClusterGroup {
  HazardClusterGroup(HazardPoint first, this.sumX, this.sumY) : items = [first];

  final List<HazardPoint> items;
  double sumX;
  double sumY;

  double get centerX => sumX / items.length;
  double get centerY => sumY / items.length;

  double get centerLat {
    var sum = 0.0;
    for (final h in items) {
      sum += h.lat;
    }
    return sum / items.length;
  }

  double get centerLng {
    var sum = 0.0;
    for (final h in items) {
      sum += h.lng;
    }
    return sum / items.length;
  }

  void add(HazardPoint h, double x, double y) {
    items.add(h);
    sumX += x;
    sumY += y;
  }
}

/// Projects WGS84 coordinates into Web Mercator world pixel coordinates at [zoom].
({double x, double y}) projectWebMercator(double lat, double lng, double zoom) {
  final scale = 256.0 * math.pow(2.0, zoom);
  final clampedLat = lat.clamp(-85.05112878, 85.05112878);
  final rad = clampedLat * math.pi / 180.0;
  final x = (lng + 180.0) / 360.0 * scale;
  final y = (1.0 - math.log(math.tan(rad) + 1.0 / math.cos(rad)) / math.pi) / 2.0 * scale;
  return (x: x, y: y);
}

/// Groups [hazards] whose centers fall within [minDistancePx] pixels (default 48 px).
List<HazardClusterGroup> clusterHazardsByPixels(
  List<HazardPoint> hazards,
  ({double x, double y}) Function(HazardPoint h) project, {
  double minDistancePx = 48.0,
}) {
  final groups = <HazardClusterGroup>[];
  final thresholdSq = minDistancePx * minDistancePx;
  for (final h in hazards) {
    final p = project(h);
    HazardClusterGroup? target;
    for (final g in groups) {
      final dx = g.centerX - p.x;
      final dy = g.centerY - p.y;
      if (dx * dx + dy * dy < thresholdSq) {
        target = g;
        break;
      }
    }
    if (target != null) {
      target.add(h, p.x, p.y);
    } else {
      groups.add(HazardClusterGroup(h, p.x, p.y));
    }
  }
  return groups;
}

/// True when [items] would separate beyond [minDistancePx] at [zoom].
bool wouldSeparateAtZoom(
  List<HazardPoint> items,
  double zoom, {
  double minDistancePx = 48.0,
}) {
  final clusters = clusterHazardsByPixels(
    items,
    (h) => projectWebMercator(h.lat, h.lng, zoom),
    minDistancePx: minDistancePx,
  );
  return clusters.length > 1;
}
