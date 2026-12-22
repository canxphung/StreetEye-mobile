import 'dart:async';
import 'package:flutter/foundation.dart';
import '../radar/radar_models.dart';
import 'route_cache_store.dart';
import 'route_snapshot.dart';
import 'streeteye_api.dart';

enum RouteDataStatus {
  /// No data for the current route yet.
  none,

  /// Up to date.
  fresh,

  /// The last refresh failed, but the cached data is still valid.
  offline,

  /// The cached data is too old to be used for alerts.
  expired,
}

/// Single source of hazards and turn cues for the current route.
///
/// Call [startRoute] when navigation begins and [endRoute] when the trip is over.
/// Read [hazards] and [turnCues] on every GPS fix; expired data is filtered out.
class OfflineRouteRepository extends ChangeNotifier {
  OfflineRouteRepository({
    required this._api,
    required this._store,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static const refreshBeforeExpiry = Duration(minutes: 10);
  static const minRefreshInterval = Duration(minutes: 1);
  static const retryDelays = [
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
  ];

  final StreetEyeApi _api;
  final RouteCacheStore _store;
  final DateTime Function() _now;

  RouteRequest? _route;
  String? _tripId;
  CachedRoute? _cached;
  RouteRequest? _refreshing;
  Object? _lastError;
  bool _connectionOffline = false;
  int _failures = 0;
  Timer? _refreshTimer;
  Timer? _expiryTimer;
  bool _disposed = false;

  /// Optional limits from `GET /api/v1/config` checked before posting a route.
  RouteLimits? routeLimits;

  RouteRequest? get route => _route;
  String? get tripId => _tripId;
  bool get isRefreshing => _route != null && identical(_refreshing, _route);

  /// Connection signal separated from snapshot expiry (true when last network call failed).
  bool get isConnectionOffline => _connectionOffline;

  /// Why the last refresh failed, or null if it succeeded.
  Object? get lastError => _lastError;

  List<HazardPoint> get hazards => _cached?.liveHazards(_now()) ?? const [];
  List<TurnCuePoint> get turnCues => _cached?.liveTurnCues(_now()) ?? const [];

  /// Time left before the cached data may no longer be used.
  Duration? get remaining => _cached?.remaining(_now());

  RouteDataStatus get status {
    final cached = _cached;
    if (cached == null) return RouteDataStatus.none;
    if (cached.isExpired(_now())) return RouteDataStatus.expired;
    return _failures > 0 ? RouteDataStatus.offline : RouteDataStatus.fresh;
  }

  /// Fetches a snapshot for preview (C2) purely in memory without modifying
  /// the active route or touching SQLite cache.
  Future<RouteSnapshot> fetchPreviewSnapshot(RouteRequest request) async {
    final limits = routeLimits;
    if (limits != null) request.validateLimits(limits);
    try {
      final snapshot = await _api.createRouteSnapshot(request);
      if (!snapshot.isFor(request)) {
        throw const FormatException('Snapshot belongs to another route');
      }
      _connectionOffline = false;
      return snapshot;
    } on ApiException {
      _connectionOffline = false;
      rethrow;
    } on Exception {
      _connectionOffline = true;
      rethrow;
    }
  }

  /// Picks up the route that was active when the app was closed. Returns false if none.
  Future<bool> restore() async {
    final cached = await _loadFromDisk();
    if (cached == null || _route != null || _disposed) return false;
    _route = cached.request;
    _tripId = cached.tripId;
    _cached = cached;
    _changed();
    await refresh();
    return true;
  }

  /// Uses the cached copy at once when there is one, then asks the server for new data.
  Future<void> startRoute(RouteRequest request, {String? tripId}) async {
    _route = request;
    _tripId = tripId ?? _tripId;
    _failures = 0;
    _lastError = null;
    if (_cached?.request.isSameRoute(request) != true) _cached = null;
    _changed();

    if (_cached == null) {
      final cached = await _loadFromDisk();
      if (!_isCurrent(request)) return;
      if (cached != null && cached.request.isSameRoute(request)) {
        _cached = cached;
        _tripId ??= cached.tripId;
        _changed();
      }
    }
    await refresh();
  }

  /// Forgets the route, on disk too, so no trip history is kept.
  Future<void> endRoute() async {
    _route = null;
    _tripId = null;
    _cached = null;
    _failures = 0;
    _lastError = null;
    _changed();
    await _store.clear();
  }

  Future<void> refresh() async {
    final route = _route;
    if (route == null || _disposed || identical(_refreshing, route)) return;
    _refreshing = route;
    _refreshTimer?.cancel();
    notifyListeners();

    try {
      final limits = routeLimits;
      if (limits != null) route.validateLimits(limits);
      final snapshot = await _api.createRouteSnapshot(route);
      // The rider may have changed or ended the route while the request was running.
      if (!_isCurrent(route)) return;
      if (!snapshot.isFor(route)) {
        throw const FormatException('Snapshot belongs to another route');
      }
      final cached = CachedRoute(
        request: route,
        snapshot: snapshot,
        receivedAt: _now(),
        tripId: _tripId,
      );
      _cached = cached;
      _failures = 0;
      _connectionOffline = false;
      _lastError = null;
      await _saveToDisk(cached);
    } on ApiException catch (e) {
      if (!_isCurrent(route)) return;
      _failures++;
      _connectionOffline = false;
      _lastError = e;
    } on Exception catch (e) {
      if (!_isCurrent(route)) return;
      _failures++;
      _connectionOffline = e is! FormatException;
      _lastError = e;
    } finally {
      if (identical(_refreshing, route)) _refreshing = null;
      if (_isCurrent(route)) _changed();
    }
  }

  bool _isCurrent(RouteRequest route) => !_disposed && identical(_route, route);

  Future<CachedRoute?> _loadFromDisk() async {
    try {
      return await _store.load();
    } on Exception catch (e) {
      debugPrint('Route cache could not be read: $e');
      return null;
    }
  }

  /// A full or broken disk must not take away data we already have in memory.
  Future<void> _saveToDisk(CachedRoute route) async {
    try {
      await _store.save(route);
      if (_route == null) await _store.clear();
    } on Exception catch (e) {
      debugPrint('Route cache could not be saved: $e');
    }
  }

  void _changed() {
    if (_disposed) return;
    _schedule();
    notifyListeners();
  }

  void _schedule() {
    _refreshTimer?.cancel();
    _expiryTimer?.cancel();
    final remaining = this.remaining;

    if (remaining != null && remaining > Duration.zero) {
      _expiryTimer = Timer(remaining, _changed);
    }
    if (_route == null || isRefreshing) return;

    final error = _lastError;
    if (error != null) {
      if (error is ApiException && !error.canRetry) return;
      final step = _failures.clamp(1, retryDelays.length) - 1;
      _refreshTimer = Timer(retryDelays[step], refresh);
    } else if (remaining != null) {
      final delay = remaining - refreshBeforeExpiry;
      _refreshTimer = Timer(delay > minRefreshInterval ? delay : minRefreshInterval, refresh);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    _expiryTimer?.cancel();
    _api.close();
    unawaited(_store.close());
    super.dispose();
  }
}
