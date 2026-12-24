import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../../services/maps/map_models.dart';
import '../../services/maps/map_service.dart';
import '../../services/maps/sample_map_service.dart';
import '../../services/offline/offline_route_repository.dart';
import '../../services/offline/route_snapshot.dart';
import '../../services/radar/audio_radar_service.dart';
import '../../services/radar/geofence_engine.dart';
import '../../services/radar/location_service.dart';
import '../../services/radar/radar_models.dart';
import '../../services/sensors/bump_recorder.dart';

/// Lifecycle states for the single active trip (B2 -> C2 -> C3 -> E1).
enum TripPhase {
  idle,
  preview,
  active,
  ending,
  review,
}

/// Snapshot of a finished trip handed to E1 post-ride review.
class TripSummary {
  const TripSummary({
    required this.tripId,
    required this.destinationName,
    required this.routeSource,
    required this.startedAt,
    required this.endedAt,
    required this.distanceMeters,
  });

  final String tripId;
  final String destinationName;
  final MapRouteSource routeSource;
  final DateTime startedAt;
  final DateTime endedAt;
  final double distanceMeters;

  Duration get duration {
    final diff = endedAt.difference(startedAt);
    return diff.isNegative ? Duration.zero : diff;
  }
}

/// Thin interface over audio alerts so TripController tests need no TTS plugin.
abstract interface class TripAudio {
  bool get muted;
  set muted(bool value);
  Future<void> init();
  void speakHazard(HazardPoint hazard);
  void enqueue(String text);
  Future<void> stop();
}

class RadarAudioAdapter implements TripAudio {
  RadarAudioAdapter(this._service);
  final AudioRadarService _service;

  @override
  bool get muted => _service.muted;
  @override
  set muted(bool value) => _service.muted = value;

  @override
  Future<void> init() => _service.init();

  @override
  void speakHazard(HazardPoint hazard) => _service.speakHazard(hazard);

  @override
  void enqueue(String text) => _service.enqueue(text);

  @override
  Future<void> stop() => _service.stop();
}

/// Coordinates the single active trip across B2, C2, C3, and E1.
///
/// Guarantees:
/// - Previewing a route (C2) never starts GPS, sensors, or SQLite route caching.
/// - Late responses from an earlier preview cannot overwrite a newer selection (T06).
/// - Each trip receives a fresh [GeofenceEngine] and a fresh `tripId`.
/// - Resuming a restored route reuses its stored `tripId` so bumps stay grouped (T04).
/// - Ending a trip guards against double-taps, stops GPS/audio, awaits all bump
///   saves, and clears the route cache before returning the summary for E1.
class TripController extends ChangeNotifier {
  /// A hazard alert clears once the point is this far behind the rider.
  static const passedHazardMeters = 10.0;

  /// Below this speed (about 7 km/h) GPS heading is too noisy to tell ahead from behind.
  static const trustHeadingSpeedMps = 2.0;

  /// Rider counts as arrived (C20) when closer than this to the destination.
  static const arrivalDistanceMeters = 30.0;

  /// Window in which passing the final segment direction also counts as arrival (C20).
  static const passedEndDistanceMeters = 60.0;

  /// C4: post-pass verification prompt is shown only below 10 km/h for rider safety.
  static const safePromptMaxSpeedMps = 10.0 / 3.6;

  /// Drop a queued C4 prompt once the rider is far beyond the hazard.
  static const postPassMaxDistanceMeters = 250.0;

  /// C21: off-route detection thresholds and VietMap quota cooldown.
  static const offRouteThresholdMeters = 40.0;
  static const offRouteFixCount = 3;
  static const rerouteMinSpeedMps = 10.0 / 3.6;
  static const rerouteCooldown = Duration(seconds: 30);

  TripController({
    required this._mapService,
    required this._routes,
    required this._location,
    required this._bumps,
    required this._audio,
    this.dataMode = 'demo',
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _routes.addListener(_onRouteRepoChanged);
    _location.onPosition = _onPosition;
    _location.onGpsWeakState = (weak) {
      if (_gpsWeak == weak) return;
      _gpsWeak = weak;
      _changed();
    };
    _location.onModeChanged = (mode) {
      if (_gpsMode == mode) return;
      _gpsMode = mode;
      _changed();
    };
  }

  final MapService _mapService;
  final OfflineRouteRepository _routes;
  final LocationService _location;
  final BumpRecorder _bumps;
  final TripAudio _audio;
  final String dataMode;
  final DateTime Function() _now;

  TripPhase _phase = TripPhase.idle;
  int _previewSeq = 0;
  bool _isPreviewLoading = false;
  PlannedRoute? _previewRoute;
  RouteSnapshot? _previewSnapshot;
  Object? _previewRouteError;
  Object? _previewSnapshotError;

  PlannedRoute? _activeRoute;
  String? _activeTripId;
  DateTime? _tripStartedAt;
  GeofenceEngine? _engine;
  Position? _lastPosition;
  bool _gpsWeak = false;
  GpsMode _gpsMode = GpsMode.moving;
  bool _restoredOfferPending = false;
  bool _arrived = false;
  bool _seenOutsideArrivalZone = false;
  DateTime? _arrivedAt;
  int _offRouteStreak = 0;
  bool _rerouting = false;
  DateTime? _lastRerouteAt;
  int _rerouteCount = 0;
  int _routeEpoch = 0;
  double _alertDistanceMeters = 100.0;
  bool _autoBumpDetect = true;
  bool _disposed = false;

  TurnCuePoint? _approachingCue;
  HazardPoint? _activeHazardAlert;
  double? _activeHazardDistanceM;
  HazardPoint? _pendingPostPassHazard;
  HazardPoint? _activePostPassPrompt;
  final Set<String> _promptedHazardIds = {};
  Future<TripSummary?>? _endingFuture;
  TripSummary? _lastSummary;

  TripPhase get phase => _phase;
  bool get isPreviewLoading => _isPreviewLoading;
  PlannedRoute? get previewRoute => _previewRoute;
  RouteSnapshot? get previewSnapshot => _previewSnapshot;
  Object? get previewRouteError => _previewRouteError;
  Object? get previewSnapshotError => _previewSnapshotError;

  PlannedRoute? get activeRoute => _activeRoute;
  String? get activeTripId => _activeTripId;
  DateTime? get tripStartedAt => _tripStartedAt;
  Position? get lastPosition => _lastPosition;

  LocationIssue? _locationIssue;
  Future<void>? _locating;

  /// Why there is no position outside a trip, or null when there is one or none was asked for.
  LocationIssue? get locationIssue => _locationIssue;

  /// Asks once for the rider's position, for B2's location dot and the route origin.
  /// The continuous GPS stream (with its foreground service) still starts only with a trip.
  /// Concurrent calls share one request.
  Future<void> refreshLocation() => _locating ??= _locateOnce().whenComplete(() => _locating = null);

  Future<void> _locateOnce() async {
    try {
      final pos = await _location.currentPosition();
      if (_disposed) return;
      // During a trip the stream is the source of truth; a late one-off fix must not move the rider back.
      if (pos != null && _phase != TripPhase.active && _phase != TripPhase.ending) _lastPosition = pos;
      _locationIssue = pos == null && _lastPosition == null ? LocationIssue.noFix : null;
    } on LocationServiceDisabledException {
      _locationIssue = LocationIssue.servicesOff;
    } on PermissionDeniedException {
      _locationIssue = LocationIssue.permissionDenied;
    } catch (_) {
      _locationIssue = _lastPosition == null ? LocationIssue.noFix : null;
    }
    _changed();
  }
  bool get gpsWeak => _gpsWeak;
  GpsMode get gpsMode => _gpsMode;
  bool get audioMuted => _audio.muted;
  double get alertDistanceMeters => _alertDistanceMeters;
  bool get autoBumpDetect => _autoBumpDetect;
  bool get restoredOfferPending => _restoredOfferPending && _routes.route != null && _phase == TripPhase.idle;
  bool get arrived => _arrived && _phase == TripPhase.active;
  DateTime? get arrivedAt => _arrivedAt;
  bool get isRerouting => _rerouting && _phase == TripPhase.active;
  int get rerouteCount => _rerouteCount;
  TripSummary? get lastSummary => _lastSummary;

  TurnCuePoint? get approachingCue => _approachingCue;
  HazardPoint? get activeHazardAlert => _activeHazardAlert;
  double? get activeHazardDistanceM => _activeHazardDistanceM;
  HazardPoint? get activePostPassPrompt => _activePostPassPrompt;

  void dismissPostPassPrompt() {
    if (_activePostPassPrompt == null) return;
    _activePostPassPrompt = null;
    _changed();
  }

  /// Hazards visible on the map right now (preview snapshot in C2, live non-expired in C3).
  List<HazardPoint> get visibleHazards {
    if (_phase == TripPhase.preview) {
      return _previewSnapshot?.hazards ?? const [];
    }
    if (_phase == TripPhase.active) {
      return _routes.hazards;
    }
    return const [];
  }

  /// Active route geometry shown on the shared map widget.
  List<GeoPoint> get visibleRoutePoints {
    if (_phase == TripPhase.preview && _previewRoute != null) {
      return _previewRoute!.points;
    }
    if (_phase == TripPhase.active) {
      if (_activeRoute != null) return _activeRoute!.points;
      final stored = _routes.route;
      if (stored != null) {
        return [for (final c in stored.coordinates) GeoPoint.fromGeoJson(c)];
      }
    }
    return const [];
  }

  /// Next maneuver from the provider as fallback text when no StreetEye cue matches (M03).
  RouteManeuver? get nextProviderManeuver {
    final route = _activeRoute;
    if (route == null || route.maneuvers.isEmpty) return null;
    final pos = _lastPosition;
    if (pos == null) return route.maneuvers.first;
    RouteManeuver? nearest;
    var best = double.infinity;
    for (final m in route.maneuvers) {
      final d = GeofenceEngine.haversineMeters(
        pos.latitude,
        pos.longitude,
        m.location.latitude,
        m.location.longitude,
      );
      if (d < best) {
        best = d;
        nearest = m;
      }
    }
    return nearest;
  }

  double? distanceTo(double lat, double lng) {
    final pos = _lastPosition;
    if (pos == null) return null;
    return GeofenceEngine.haversineMeters(pos.latitude, pos.longitude, lat, lng);
  }

  void markRestoredRouteAvailable() {
    if (_routes.route != null && _phase == TripPhase.idle) {
      _restoredOfferPending = true;
      _changed();
    }
  }

  void dismissRestoredOffer() {
    _restoredOfferPending = false;
    unawaited(_routes.endRoute());
    _changed();
  }

  void toggleMute() {
    setAudioMuted(!_audio.muted);
  }

  void setAudioMuted(bool muted) {
    if (_audio.muted == muted) return;
    _audio.muted = muted;
    _changed();
  }

  void setAlertDistanceMeters(double meters) {
    final clamped = meters.clamp(50.0, 200.0);
    if (_alertDistanceMeters == clamped) return;
    _alertDistanceMeters = clamped;
    _changed();
  }

  void setAutoBumpDetect(bool enabled) {
    if (_autoBumpDetect == enabled) return;
    _autoBumpDetect = enabled;
    _changed();
  }

  /// Plans a route and fetches its preview snapshot in memory without starting tracking.
  Future<void> previewDestination(PlaceLocation destination) async {
    final seq = ++_previewSeq;
    _phase = TripPhase.preview;
    _isPreviewLoading = true;
    _previewRoute = null;
    _previewSnapshot = null;
    _previewRouteError = null;
    _previewSnapshotError = null;
    _changed();

    final origin = await _originFor(destination);
    if (seq != _previewSeq) return;
    PlannedRoute planned;
    try {
      planned = await _mapService.planRoute(
        origin: origin,
        destination: destination,
        dataMode: dataMode,
      );
    } on Exception catch (e) {
      if (seq != _previewSeq || _disposed) return;
      _isPreviewLoading = false;
      _previewRouteError = e;
      _changed();
      return;
    }

    if (seq != _previewSeq || _disposed) return;
    _previewRoute = planned;
    _changed();

    try {
      final snapshot = await _routes.fetchPreviewSnapshot(planned.toRouteRequest());
      if (seq != _previewSeq || _disposed) return;
      _previewSnapshot = snapshot;
    } on Exception catch (e) {
      if (seq != _previewSeq || _disposed) return;
      _previewSnapshotError = e;
    } finally {
      if (seq == _previewSeq && !_disposed) {
        _isPreviewLoading = false;
        _changed();
      }
    }
  }

  /// Cancels C2 preview cleanly: never starts GPS, sensors, or SQLite route caching.
  void cancelPreview() {
    _previewSeq++;
    _isPreviewLoading = false;
    _previewRoute = null;
    _previewSnapshot = null;
    _previewRouteError = null;
    _previewSnapshotError = null;
    if (_phase == TripPhase.preview) {
      _phase = TripPhase.idle;
    }
    _changed();
  }

  /// Starts C3 navigation from the current C2 preview route.
  Future<void> startTrip() async {
    final route = _previewRoute;
    if (route == null || _phase == TripPhase.active || _phase == TripPhase.ending) return;

    final tripId = _generateTripId();
    _previewSeq++;
    _activeRoute = route;
    _activeTripId = tripId;
    _tripStartedAt = _now().toUtc();
    _engine = GeofenceEngine();
    _approachingCue = null;
    _activeHazardAlert = null;
    _activeHazardDistanceM = null;
    _pendingPostPassHazard = null;
    _activePostPassPrompt = null;
    _promptedHazardIds.clear();
    _arrived = false;
    _seenOutsideArrivalZone = false;
    _arrivedAt = null;
    _offRouteStreak = 0;
    _rerouting = false;
    _lastRerouteAt = null;
    _rerouteCount = 0;
    _routeEpoch++;
    _previewRoute = null;
    _previewSnapshot = null;
    _previewRouteError = null;
    _previewSnapshotError = null;
    _restoredOfferPending = false;
    _lastSummary = null;
    _phase = TripPhase.active;
    _changed();

    if (_autoBumpDetect) _bumps.startTrip(tripId: tripId);
    unawaited(_audio.init());
    unawaited(_routes.startRoute(route.toRouteRequest(), tripId: tripId));
    await _location.start();
  }

  /// Switches the active route cleanly (e.g., ĐHQG -> Quận 10, T06).
  Future<void> switchActiveRoute(PlannedRoute route) async {
    if (_phase != TripPhase.active) return;
    _activeRoute = route;
    _engine = GeofenceEngine();
    _approachingCue = null;
    _activeHazardAlert = null;
    _activeHazardDistanceM = null;
    _pendingPostPassHazard = null;
    _activePostPassPrompt = null;
    _promptedHazardIds.clear();
    _arrived = false;
    _seenOutsideArrivalZone = false;
    _arrivedAt = null;
    _offRouteStreak = 0;
    _rerouting = false;
    _routeEpoch++;
    _changed();
    await _routes.startRoute(route.toRouteRequest(), tripId: _activeTripId);
  }

  /// Resumes a route restored from SQLite only after explicit user consent.
  Future<void> resumeRestoredTrip() async {
    final stored = _routes.route;
    if (stored == null || _phase == TripPhase.active || _phase == TripPhase.ending) return;

    final tripId = _routes.tripId ?? _generateTripId();
    _activeTripId = tripId;
    _activeRoute = PlannedRoute(
      routeRevision: stored.routeRevision,
      origin: GeoPoint.fromGeoJson(stored.coordinates.first),
      destination: PlaceLocation(
        refId: stored.routeRevision,
        name: 'Tuyến đang đi',
        address: 'Khôi phục từ bộ nhớ cục bộ',
        point: GeoPoint.fromGeoJson(stored.coordinates.last),
        source: _mapService.source,
      ),
      coordinates: stored.coordinates,
      maneuvers: const [],
      distanceMeters: stored.lengthMeters,
      durationSeconds: (stored.lengthMeters / 8.33).round().clamp(60, 36000),
      source: _mapService.source,
      dataMode: stored.dataMode,
    );
    _tripStartedAt = _now().toUtc();
    _engine = GeofenceEngine();
    _approachingCue = null;
    _activeHazardAlert = null;
    _activeHazardDistanceM = null;
    _pendingPostPassHazard = null;
    _activePostPassPrompt = null;
    _promptedHazardIds.clear();
    _arrived = false;
    _seenOutsideArrivalZone = false;
    _arrivedAt = null;
    _offRouteStreak = 0;
    _rerouting = false;
    _lastRerouteAt = null;
    _rerouteCount = 0;
    _routeEpoch++;
    _restoredOfferPending = false;
    _lastSummary = null;
    _phase = TripPhase.active;
    _changed();

    if (_autoBumpDetect) _bumps.startTrip(tripId: tripId);
    unawaited(_audio.init());
    unawaited(_routes.refresh());
    await _location.start();
  }

  /// Ends the active trip with a double-tap guard and returns its summary for E1.
  Future<TripSummary?> endTrip() {
    final inFlight = _endingFuture;
    if (inFlight != null) return inFlight;
    if (_phase != TripPhase.active) return Future.value(null);

    final run = _finishTrip();
    _endingFuture = run;
    return run.whenComplete(() => _endingFuture = null);
  }

  Future<TripSummary> _finishTrip() async {
    _phase = TripPhase.ending;
    _changed();

    final summary = TripSummary(
      tripId: _activeTripId ?? '',
      destinationName: _activeRoute?.destination.name ?? 'Chuyến đi StreetEye',
      routeSource: _activeRoute?.source ?? _mapService.source,
      startedAt: _tripStartedAt ?? _now().toUtc(),
      endedAt: _arrivedAt ?? _now().toUtc(),
      distanceMeters: _activeRoute?.distanceMeters ?? _routes.route?.lengthMeters ?? 0,
    );

    await _location.stop();
    await _audio.stop();
    await _bumps.endTrip();
    await _routes.endRoute();

    _engine = null;
    _approachingCue = null;
    _activeHazardAlert = null;
    _activeHazardDistanceM = null;
    _pendingPostPassHazard = null;
    _activePostPassPrompt = null;
    _promptedHazardIds.clear();
    _arrived = false;
    _seenOutsideArrivalZone = false;
    _arrivedAt = null;
    _offRouteStreak = 0;
    _rerouting = false;
    _lastRerouteAt = null;
    _routeEpoch++;
    _activeRoute = null;
    _activeTripId = null;
    _tripStartedAt = null;
    _lastSummary = summary;
    _phase = TripPhase.review;
    _changed();
    return summary;
  }

  /// Returns to B2 after closing E1 post-ride review.
  void finishReview() {
    _lastSummary = null;
    if (_phase == TripPhase.review) {
      _phase = TripPhase.idle;
      _changed();
    }
  }

  /// Demo destinations keep their fixed demo origin; real places start where the rider is.
  Future<GeoPoint> _originFor(PlaceLocation destination) async {
    if (destination.refId == SampleMapService.dhqgDestination.refId) {
      return SampleMapService.dhqgOrigin;
    }
    if (destination.refId == SampleMapService.q10Destination.refId) {
      return SampleMapService.q10Origin;
    }
    if (_lastPosition == null) await refreshLocation();
    final pos = _lastPosition;
    if (pos != null) {
      return GeoPoint(latitude: pos.latitude, longitude: pos.longitude);
    }
    return SampleMapService.dhqgOrigin;
  }

  void _onPosition(Position pos) {
    _lastPosition = pos;
    _locationIssue = null;
    if (_phase != TripPhase.active || _arrived) {
      _changed();
      return;
    }

    _bumps.addFix(pos);

    final activeRoute = _activeRoute;
    if (activeRoute != null && _shouldMarkArrived(pos, activeRoute)) {
      _markArrived();
      return;
    }

    if (activeRoute != null && !_rerouting && _checkOffRoute(pos, activeRoute)) {
      unawaited(_rerouteFrom(pos, activeRoute.destination));
    }

    final engine = _engine;
    final hazards = _routes.hazards;
    final cues = _routes.turnCues;

    if (engine != null) {
      final alerts = engine.evaluate(
        userLat: pos.latitude,
        userLng: pos.longitude,
        userHeading: pos.heading,
        hazards: hazards,
        turnCues: cues,
        onApproachingTurn: (cue) {
          _approachingCue = cue;
          _audio.enqueue(cue.instructionVi);
        },
        onPassedTurn: (maneuverId) {
          if (_approachingCue?.maneuverId == maneuverId) {
            _approachingCue = null;
          }
        },
        alertDistanceMeters: _alertDistanceMeters,
      );

      for (final h in alerts) {
        _activeHazardAlert = h;
        _activeHazardDistanceM =
            GeofenceEngine.haversineMeters(pos.latitude, pos.longitude, h.lat, h.lng);
        _audio.speakHazard(h);
      }

      // Refresh distance to currently shown hazard alert, or clear if passed/expired.
      final active = _activeHazardAlert;
      if (active != null) {
        final stillLive = hazards.any((h) => h.id == active.id);
        final dist = GeofenceEngine.haversineMeters(pos.latitude, pos.longitude, active.lat, active.lng);
        // Behind the rider: the banner would count up and hide the next turn. GPS heading is
        // only trusted while moving, and right on top of the point its bearing is noise.
        final behind = dist > passedHazardMeters &&
            pos.speed >= trustHeadingSpeedMps &&
            GeofenceEngine.angularDifference(
                  pos.heading,
                  GeofenceEngine.bearingDegrees(pos.latitude, pos.longitude, active.lat, active.lng),
                ) >
                90;
        if (!stillLive || dist > _alertDistanceMeters + 20 || behind) {
          if (behind && stillLive && !_promptedHazardIds.contains(active.id)) {
            _pendingPostPassHazard = active;
          }
          _activeHazardAlert = null;
          _activeHazardDistanceM = null;
        } else {
          _activeHazardDistanceM = dist;
        }
      }

      // C4: evaluate safe-speed gate (< 10 km/h) for post-pass verification prompt.
      final shown = _activePostPassPrompt;
      if (shown != null) {
        if (pos.speed >= safePromptMaxSpeedMps) {
          _activePostPassPrompt = null;
        }
      } else {
        final candidate = _pendingPostPassHazard;
        if (candidate != null) {
          final stillLive = hazards.any((h) => h.id == candidate.id);
          final dist = GeofenceEngine.haversineMeters(
            pos.latitude,
            pos.longitude,
            candidate.lat,
            candidate.lng,
          );
          if (!stillLive || dist > postPassMaxDistanceMeters) {
            _pendingPostPassHazard = null;
          } else if (pos.speed < safePromptMaxSpeedMps) {
            _activePostPassPrompt = candidate;
            _promptedHazardIds.add(candidate.id);
            _pendingPostPassHazard = null;
          }
        }
      }
    }

    _changed();
  }

  bool _shouldMarkArrived(Position pos, PlannedRoute route) {
    final dest = route.destination.point;
    final distToDest = GeofenceEngine.haversineMeters(
      pos.latitude,
      pos.longitude,
      dest.latitude,
      dest.longitude,
    );
    if (distToDest > arrivalDistanceMeters) {
      _seenOutsideArrivalZone = true;
    }
    final canArrive = _seenOutsideArrivalZone || route.distanceMeters >= passedEndDistanceMeters;
    if (!canArrive) return false;
    if (distToDest < arrivalDistanceMeters) return true;
    if (distToDest < passedEndDistanceMeters &&
        route.points.length >= 2 &&
        pos.speed >= trustHeadingSpeedMps) {
      final prev = route.points[route.points.length - 2];
      final legBearing = GeofenceEngine.bearingDegrees(
        prev.latitude,
        prev.longitude,
        dest.latitude,
        dest.longitude,
      );
      final toDestBearing = GeofenceEngine.bearingDegrees(
        pos.latitude,
        pos.longitude,
        dest.latitude,
        dest.longitude,
      );
      return GeofenceEngine.angularDifference(legBearing, toDestBearing) > 90;
    }
    return false;
  }

  bool _checkOffRoute(Position pos, PlannedRoute route) {
    if (pos.speed <= rerouteMinSpeedMps || route.points.length < 2) return false;
    final poly = [for (final p in route.points) (lat: p.latitude, lng: p.longitude)];
    final dist = GeofenceEngine.distanceToPolylineMeters(pos.latitude, pos.longitude, poly);
    if (dist <= offRouteThresholdMeters) {
      _offRouteStreak = 0;
      return false;
    }
    _offRouteStreak++;
    if (_offRouteStreak < offRouteFixCount) return false;
    final last = _lastRerouteAt;
    if (last != null && _now().difference(last) < rerouteCooldown) return false;
    return true;
  }

  /// C21: recalculates the route from the rider's current GPS position and saves a new snapshot.
  Future<void> _rerouteFrom(Position pos, PlaceLocation destination) async {
    final epoch = _routeEpoch;
    final tripId = _activeTripId;
    _rerouting = true;
    _offRouteStreak = 0;
    _lastRerouteAt = _now();
    _changed();
    try {
      final replanned = await _mapService.planRoute(
        origin: GeoPoint(latitude: pos.latitude, longitude: pos.longitude),
        destination: destination,
        dataMode: dataMode,
      );
      if (_disposed || epoch != _routeEpoch || _phase != TripPhase.active || _arrived) {
        return;
      }
      _activeRoute = replanned;
      _engine = GeofenceEngine();
      _approachingCue = null;
      _activeHazardAlert = null;
      _activeHazardDistanceM = null;
      _pendingPostPassHazard = null;
      _activePostPassPrompt = null;
      _rerouteCount++;
      _rerouting = false;
      _changed();
      await _routes.startRoute(replanned.toRouteRequest(), tripId: tripId);
    } on Exception {
      // Keep the existing route; cooldown stays active to protect VietMap quota.
      if (!_disposed && epoch == _routeEpoch) {
        _rerouting = false;
        _changed();
      }
    }
  }

  void _markArrived() {
    _arrived = true;
    _arrivedAt = _now().toUtc();
    _approachingCue = null;
    _activeHazardAlert = null;
    _activeHazardDistanceM = null;
    _pendingPostPassHazard = null;
    _activePostPassPrompt = null;
    _audio.enqueue('Bạn đã đến nơi.');
    unawaited(_location.stop());
    _changed();
  }

  void _onRouteRepoChanged() {
    if (_phase == TripPhase.active && _routes.status == RouteDataStatus.expired) {
      // C10: immediately clear active alerts and landmark cues once snapshot expires.
      _approachingCue = null;
      _activeHazardAlert = null;
      _activeHazardDistanceM = null;
    }
    _changed();
  }

  int _tripSeq = 0;
  String _generateTripId() {
    _tripSeq++;
    return 'trip-${_now().toUtc().millisecondsSinceEpoch}-$_tripSeq';
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _routes.removeListener(_onRouteRepoChanged);
    unawaited(_location.stop());
    unawaited(_audio.stop());
    super.dispose();
  }
}
