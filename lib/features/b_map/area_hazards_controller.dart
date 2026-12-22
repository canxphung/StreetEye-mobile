import 'package:flutter/foundation.dart';

import '../../services/maps/map_models.dart';
import '../../services/offline/streeteye_api.dart';
import '../../services/radar/radar_models.dart';

/// State of the idle B2 viewport hazard query backing B1, B3, and B11.
enum AreaHazardsStatus {
  loading,
  loaded,
  offline,
}

/// Filter chips shown beneath the B2 search bar (`Sau · B2`).
enum HazardFilter {
  all('Tất cả', null),
  pothole('Ổ gà', 'pothole'),
  flood('Ngập', 'flood'),
  construction('Công trình', 'roadwork');

  const HazardFilter(this.label, this.apiType);
  final String label;
  final String? apiType;
}

/// Loads open hazards around the rider for B2 preview (B1/B3/B11).
///
/// Active navigation never reads this controller; C3 strictly uses
/// [OfflineRouteRepository]'s atomic, expiry-checked route snapshots.
class AreaHazardsController extends ChangeNotifier {
  AreaHazardsController({
    required this._api,
    this.dataMode = 'demo',
    this.radiusDeg = 0.015,
  });

  final StreetEyeApi _api;
  final String dataMode;

  /// Half-width/height of the bounding box queried when GPS is available (~1.6 km).
  final double radiusDeg;

  // Covers both seeded demo areas (`bk`/`q10` and `dhqg`) when no GPS fix exists yet.
  static const _fallbackMinLat = 10.76;
  static const _fallbackMaxLat = 10.89;
  static const _fallbackMinLng = 106.65;
  static const _fallbackMaxLng = 106.81;

  AreaHazardsStatus _status = AreaHazardsStatus.loading;
  List<HazardPoint> _hazards = const [];
  HazardFilter _filter = HazardFilter.all;
  Object? _lastError;
  int _seq = 0;
  bool _disposed = false;

  AreaHazardsStatus get status => _status;
  List<HazardPoint> get allHazards => _hazards;
  HazardFilter get filter => _filter;
  Object? get lastError => _lastError;

  List<HazardPoint> get filteredHazards {
    final type = _filter.apiType;
    if (type == null) return _hazards;
    return [for (final h in _hazards) if (h.type == type) h];
  }

  void setFilter(HazardFilter next) {
    if (_filter == next) return;
    _filter = next;
    _changed();
  }

  Future<void> loadAround(GeoPoint? center) async {
    final seq = ++_seq;
    _status = AreaHazardsStatus.loading;
    _lastError = null;
    _changed();

    final minLat = center != null ? center.latitude - radiusDeg : _fallbackMinLat;
    final maxLat = center != null ? center.latitude + radiusDeg : _fallbackMaxLat;
    final minLng = center != null ? center.longitude - radiusDeg : _fallbackMinLng;
    final maxLng = center != null ? center.longitude + radiusDeg : _fallbackMaxLng;

    try {
      final result = await _api.listHazards(
        dataMode: dataMode,
        minLongitude: minLng,
        minLatitude: minLat,
        maxLongitude: maxLng,
        maxLatitude: maxLat,
      );
      if (seq != _seq || _disposed) return;
      _hazards = result.data;
      _status = AreaHazardsStatus.loaded;
      _lastError = null;
    } on Exception catch (e) {
      if (seq != _seq || _disposed) return;
      _lastError = e;
      _status = AreaHazardsStatus.offline;
    }
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
