import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../config/streeteye_env.dart';
import '../models/p1_hazard_models.dart';
import '../models/p1_landmark_models.dart';
import '../models/p1_route_models.dart';
import '../services/adapters/landmark_photo_enrichment_service.dart';
import '../services/adapters/route_planner_service.dart';
import '../services/adapters/snapshot_enrichment_adapter.dart';
import '../services/adapters/streeteye_catalog_adapter.dart';
import '../services/contributions/contribution.dart';
import '../services/contributions/contribution_repository.dart';
import '../services/demo/demo_trip.dart';
import '../services/monitoring/app_monitor.dart';
import '../services/offline/route_sync_service.dart';
import '../services/preferences/app_preferences.dart';
import '../services/radar/audio_radar_service.dart';
import '../services/radar/geofence_engine.dart';
import '../services/radar/location_service.dart';
import '../services/radar/radar_models.dart';
import '../services/sensors/trip_sensor_service.dart';
import '../services/trips/trip_history_store.dart';
import 'landmark_card_controller.dart';
import 'location_permission_controller.dart';

/// Top-level journey stage inside the "Tìm đường" tab.
enum P1NavigationPhase {
  explore,
  routePreview,
  navigating,
}

/// Live distance-staged banner for an upcoming hazard (Figma v0.3 C24–C25: 80m & 20m cues).
class ApproachingHazardNotice {
  const ApproachingHazardNotice({
    required this.hazard,
    required this.distanceMeters,
  });

  final EnrichedHazard hazard;
  final double distanceMeters;

  /// Rounds distance into calm, glanceable steps (e.g. 80 m, 50 m, 20 m).
  String get formattedDistance {
    if (distanceMeters <= 25) return '20 m';
    if (distanceMeters <= 55) return '50 m';
    if (distanceMeters <= 90) return '80 m';
    return '${(distanceMeters / 10).round() * 10} m';
  }

  String get bannerText => '${hazard.category.labelVi} phía trước · $formattedDistance';
}

/// Central P1 state coordinator bridging Map/Preview/Landmark UI with P3 & P4 services.
class NavigationController extends ChangeNotifier {
  NavigationController({
    required this.env,
    required this.routePlanner,
    required this.catalogAdapter,
    required this.offlineRoutes,
    required this.geofenceEngine,
    required this.locationService,
    required this.audioService,
    required this.tripSensors,
    required this.contributions,
    required this.permissionController,
    required this.landmarkCardController,
    this.onWakelockToggle,
    this.preferences,
    this.tripHistory,
    LandmarkPhotoEnrichmentService? photoEnricher,
    DateTime Function()? now,
  })  : _photoEnricher = photoEnricher ?? LandmarkPhotoEnrichmentService(),
        _now = now ?? DateTime.now {
    if (preferences != null) {
      _audioEnabled = preferences!.voiceAlertsEnabled;
      _hazardAlertsEnabled = preferences!.hazardAlertsEnabled;
    }
    offlineRoutes.addListener(_onOfflineRouteChanged);
    _wireLocationCallbacks();
  }

  final StreetEyeEnv env;
  final RoutePlannerService routePlanner;
  final StreetEyeCatalogAdapter catalogAdapter;
  final RouteSyncService offlineRoutes;
  final GeofenceEngine geofenceEngine;
  final LocationService locationService;
  final AudioRadarService audioService;
  final TripSensorService tripSensors;
  final ContributionRepository contributions;
  final LocationPermissionController permissionController;
  final LandmarkCardController landmarkCardController;
  final Future<void> Function(bool enabled)? onWakelockToggle;
  final AppPreferences? preferences;
  final TripHistoryStore? tripHistory;
  final LandmarkPhotoEnrichmentService _photoEnricher;
  final DateTime Function() _now;

  P1NavigationPhase _phase = P1NavigationPhase.explore;
  bool _disposed = false;

  // Explore, Search & Dropped Map Pin state
  String _searchQuery = '';
  List<DestinationPlace> _searchResults = const [];
  bool _isSearching = false;
  String? _searchError;
  Timer? _searchDebounce;
  Completer<void>? _searchCompleter;
  int _searchSeq = 0;
  List<EnrichedHazard> _viewportHazards = const [];
  bool _isLoadingViewport = false;
  String? _viewportError;
  DestinationPlace? _tappedPlace;
  bool _isResolvingTappedPlace = false;

  // Live GPS & Camera state
  Position? _currentPosition;
  Position? _latestFix;
  DateTime? _latestFixAt;
  GeoPoint _userLocation = StreetEyePilotData.defaultQ10Origin;
  double _userHeadingDeg = 0;
  bool _hasRealGpsFix = false;
  bool _isLocatingUser = false;
  String? _locationNotice;
  int _cameraMoveVersion = 0;
  StreamSubscription<Position>? _webPositionSub;

  // Demo trip: the rider's real position is put back when it ends.
  DemoTrip? _demoTrip;
  ({
    Position? position,
    Position? latestFix,
    DateTime? latestFixAt,
    GeoPoint userLocation,
    bool hasRealGpsFix,
  })? _beforeDemo;

  // Route Preview state
  DestinationPlace? _selectedDestination;
  List<PlannedRouteOption> _routeOptions = const [];
  int _selectedRouteIndex = 0;
  final Map<String, EnrichedSnapshotData> _previewSnapshots = {};
  bool _isLoadingRoutes = false;
  bool _isLoadingPreviewSnapshot = false;
  bool _isEnrichingLandmarkPhotos = false;
  String? _routeError;

  bool get isEnrichingLandmarkPhotos => _isEnrichingLandmarkPhotos;

  /// Looks up the enriched landmark cue for a given maneuver ID (if any).
  EnrichedTurnCue? cueForManeuver(String maneuverId) {
    for (final cue in activeTurnCues) {
      if (cue.maneuverId == maneuverId) return cue;
    }
    return null;
  }

  // Active Navigation state
  bool _isFollowingUser = true;
  bool _audioEnabled = true;
  bool _hazardAlertsEnabled = true;
  String? _activeTripId;
  DateTime? _tripStartedAt;
  double _tripDistanceMeters = 0;
  Position? _lastTripPos;
  bool _isGpsWeak = false;
  bool _isSimulatedOffline = false;
  bool _isTrackingGps = false;
  bool _isOffRoute = false;
  int _currentManeuverIndex = 0;
  double? _distanceToNextManeuverMeters;
  ApproachingHazardNotice? _approachingHazard;
  HazardPoint? _recentlyPassedHazard;

  /// Passed, but the bike has not been slow enough to ask about it yet.
  HazardPoint? _hazardToVerify;

  /// Heading while riding. A standing bike often reports 0 instead.
  double? _travelHeadingDeg;

  /// Answering a question while riding faster than this is not safe.
  static const double _verifyBelowMps = 10 / 3.6;

  /// The server ignores votes from further away than 30 m plus the GPS accuracy.
  static const double _verifyWithinMeters = 30;

  static const double _headingReliableFromMps = 1.5;
  List<EnrichedHazard> _devSimulatedHazards = const [];
  final Map<String, List<LandmarkImageInfo>> _onlineLandmarkImagesByCueId = {};
  double _remainingDistanceMeters = 0;
  int _remainingDurationSeconds = 0;

  // Getters
  P1NavigationPhase get phase => _phase;
  String get searchQuery => _searchQuery;
  List<DestinationPlace> get searchResults =>
      _searchQuery.trim().isEmpty ? routePlanner.pilotPresets : _searchResults;
  bool get isSearching => _isSearching;
  String? get searchError => _searchError;
  List<EnrichedHazard> get viewportHazards => _viewportHazards;
  bool get isLoadingViewport => _isLoadingViewport;
  String? get viewportError => _viewportError;
  DestinationPlace? get tappedPlace => _tappedPlace;
  bool get isResolvingTappedPlace => _isResolvingTappedPlace;

  Position? get currentPosition => _currentPosition;

  /// Newest fix from the device, even one too inaccurate for guidance.
  Position? get latestFix => _latestFix;

  /// Time since [latestFix] arrived; null before the first fix. Also null on web,
  /// whose stream stays silent while standing still, so silence is not lost GPS.
  Duration? get latestFixAge {
    final at = _latestFixAt;
    return at == null || kIsWeb ? null : _now().difference(at);
  }

  GeoPoint get userLocation => _userLocation;
  double get userHeadingDeg => _userHeadingDeg;
  bool get hasRealGpsFix => _hasRealGpsFix;
  bool get isLocatingUser => _isLocatingUser;
  String? get locationNotice => _locationNotice;
  int get cameraMoveVersion => _cameraMoveVersion;

  DestinationPlace? get selectedDestination => _selectedDestination;
  List<PlannedRouteOption> get routeOptions => _routeOptions;
  int get selectedRouteIndex => _selectedRouteIndex;
  PlannedRouteOption? get selectedRoute =>
      _routeOptions.isNotEmpty && _selectedRouteIndex < _routeOptions.length
          ? _routeOptions[_selectedRouteIndex]
          : null;
  PlannedRouteOption? get alternativeRoute =>
      _routeOptions.length > 1
          ? _routeOptions[_selectedRouteIndex == 0 ? 1 : 0]
          : null;

  EnrichedSnapshotData? get selectedPreviewSnapshot {
    final route = selectedRoute;
    if (route == null) return null;
    return _previewSnapshots[route.id];
  }

  bool get isLoadingRoutes => _isLoadingRoutes;
  bool get isLoadingPreviewSnapshot => _isLoadingPreviewSnapshot;
  String? get routeError => _routeError;

  bool get isFollowingUser => _isFollowingUser;
  bool get audioEnabled => _audioEnabled;
  bool get hazardAlertsEnabled => _hazardAlertsEnabled;
  String? get activeTripId => _activeTripId;
  bool get isGpsWeak => _isGpsWeak;
  bool get isSimulatedOffline => _isSimulatedOffline;
  bool get isTrackingGps => _isTrackingGps;
  bool get isOffRoute => _isOffRoute;
  double? get distanceToNextManeuverMeters => _distanceToNextManeuverMeters;
  ApproachingHazardNotice? get approachingHazard => _approachingHazard;
  HazardPoint? get recentlyPassedHazard => _recentlyPassedHazard;
  double get remainingDistanceMeters => _remainingDistanceMeters;
  int get remainingDurationSeconds => _remainingDurationSeconds;

  RouteDataStatus get effectiveRouteDataStatus {
    if (_isSimulatedOffline) {
      return activeHazards.isEmpty && offlineRoutes.status == RouteDataStatus.expired
          ? RouteDataStatus.expired
          : RouteDataStatus.offline;
    }
    return offlineRoutes.status;
  }

  bool get isEffectivelyOffline =>
      _isSimulatedOffline ||
      offlineRoutes.status == RouteDataStatus.offline ||
      offlineRoutes.status == RouteDataStatus.expired;

  bool get isDemoTrip => _demoTrip != null;

  /// Reports from a demo trip are real requests, so they must only reach demo data.
  bool get canRunDemoTrip => !kIsWeb && env.dataMode == 'demo';

  /// Active hazards displayed on the map (respects cache expiry during navigation).
  List<EnrichedHazard> get activeHazards {
    final demo = _demoTrip;
    return demo == null || _phase == P1NavigationPhase.explore
        ? _loadedHazards
        : demo.fillGaps(_loadedHazards);
  }

  List<EnrichedHazard> get _loadedHazards {
    if (_phase == P1NavigationPhase.explore) {
      return _viewportHazards.isNotEmpty ? _viewportHazards : _devSimulatedHazards;
    }
    if (_phase == P1NavigationPhase.routePreview) {
      final serverHazards = selectedPreviewSnapshot?.hazards ?? const <EnrichedHazard>[];
      return serverHazards.isNotEmpty ? serverHazards : _devSimulatedHazards;
    }
    if (offlineRoutes.status == RouteDataStatus.expired && !_isSimulatedOffline) {
      return const [];
    }
    if (offlineRoutes.hazards.isNotEmpty) {
      final previewById = {
        for (final h in selectedPreviewSnapshot?.hazards ?? const <EnrichedHazard>[])
          h.id: h,
      };
      return [
        for (final h in offlineRoutes.hazards)
          previewById[h.id] ?? EnrichedHazard.fromHazardPoint(h),
      ];
    }
    final preview = selectedPreviewSnapshot?.hazards ?? const <EnrichedHazard>[];
    return preview.isNotEmpty ? preview : _devSimulatedHazards;
  }

  /// Active turn cues enriched with online/mock landmark images.
  List<EnrichedTurnCue> get activeTurnCues {
    final previewCues = selectedPreviewSnapshot?.turnCues ?? const <EnrichedTurnCue>[];
    if (previewCues.isNotEmpty) {
      return [
        for (final cue in previewCues)
          if (cue.cueId != null &&
              _onlineLandmarkImagesByCueId.containsKey(cue.cueId) &&
              cue.images.isEmpty)
            cue.copyWith(images: _onlineLandmarkImagesByCueId[cue.cueId])
          else
            cue,
      ];
    }
    return [
      for (final c in offlineRoutes.turnCues) EnrichedTurnCue.fromTurnCuePoint(c),
    ];
  }

  /// Live upcoming maneuver tracked along the active route.
  RouteManeuver? get nextManeuver {
    final route = selectedRoute;
    if (route == null || route.maneuvers.isEmpty) return null;
    final idx = _currentManeuverIndex.clamp(0, route.maneuvers.length - 1);
    return route.maneuvers[idx];
  }

  Future<void> initialize() async {
    final prefs = preferences;
    if (prefs != null) {
      _audioEnabled = prefs.voiceAlertsEnabled;
      _hazardAlertsEnabled = prefs.hazardAlertsEnabled;
    }
    unawaited(contributions.start());
    if (!kIsWeb) {
      try {
        await audioService.init();
      } on Object {
        // Ignore TTS/audio session init errors in non-mobile/test environments.
      }
      unawaited(offlineRoutes.restore());
    }
    await permissionController.checkStatus();
    // Try acquiring a live GPS fix on both Android and Web immediately.
    unawaited(locateCurrentPosition(requestPermissionIfNeeded: kIsWeb));
    unawaited(loadViewportHazards(const GeoBounds(
      minLat: 10.755,
      minLng: 106.645,
      maxLat: 10.895,
      maxLng: 106.820,
    )));
  }

  /// Actively acquires live GPS from device or browser Geolocation API.
  Future<bool> locateCurrentPosition({bool requestPermissionIfNeeded = true}) async {
    if (_disposed || _isLocatingUser) return false;
    _isLocatingUser = true;
    _locationNotice = null;
    _notify();

    try {
      if (!kIsWeb) {
        if (!permissionController.isGranted) {
          if (!requestPermissionIfNeeded) {
            _isLocatingUser = false;
            _notify();
            return false;
          }
          final status = await permissionController.requestForNavigation();
          if (status != LocationPermissionPhase.granted) {
            _isLocatingUser = false;
            _locationNotice = 'Chưa được cấp quyền vị trí để định vị tại chỗ.';
            _notify();
            return false;
          }
        }
      } else {
        final perm = await Geolocator.checkPermission();
        if (perm == LocationPermission.denied && requestPermissionIfNeeded) {
          final asked = await Geolocator.requestPermission();
          if (asked == LocationPermission.denied ||
              asked == LocationPermission.deniedForever) {
            _isLocatingUser = false;
            _locationNotice =
                'Trình duyệt đang chặn quyền Vị trí. Hãy cho phép Location ở biểu tượng ổ khóa trên thanh địa chỉ.';
            _notify();
            return false;
          }
        } else if (perm == LocationPermission.deniedForever) {
          _isLocatingUser = false;
          _locationNotice =
              'Quyền Vị trí trên trình duyệt đang bị chặn. Mở cài đặt trang web để bật lại.';
          _notify();
          return false;
        }
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 12),
        ),
      );
      if (_disposed) return false;
      if (isDemoTrip) {
        // A late GPS fix must not pull the bike off the demo route.
        _isLocatingUser = false;
        return false;
      }

      _currentPosition = pos;
      _rememberFix(pos);
      _userLocation = GeoPoint(latitude: pos.latitude, longitude: pos.longitude);
      if (pos.heading.isFinite && pos.heading >= 0) {
        _userHeadingDeg = pos.heading;
      }
      _hasRealGpsFix = true;
      _locationNotice = null;
      _cameraMoveVersion++;
      _isLocatingUser = false;
      _notify();

      unawaited(loadViewportHazards(GeoBounds(
        minLat: pos.latitude - 0.02,
        minLng: pos.longitude - 0.02,
        maxLat: pos.latitude + 0.02,
        maxLng: pos.longitude + 0.02,
      )));
      return true;
    } on Object {
      if (_disposed) return false;
      _isLocatingUser = false;
      _locationNotice = kIsWeb
          ? 'Không lấy được vị trí trình duyệt (kiểm tra quyền Vị trí hoặc GPS của máy). Đang dùng tâm bản đồ Quận 10.'
          : 'Không lấy được tín hiệu GPS hiện tại. Hãy bật Vị trí ngoài trời và thử lại.';
      _notify();
      return false;
    }
  }

  void dismissLocationNotice() {
    if (_locationNotice == null) return;
    _locationNotice = null;
    _notify();
  }

  /// Drops a pin anywhere on the map, reverse-geocodes its street name, and offers "Chỉ đường".
  Future<void> selectMapPoint(GeoPoint point) async {
    if (_disposed) return;
    _isResolvingTappedPlace = true;
    _tappedPlace = DestinationPlace(
      id: 'pin-${point.latitude.toStringAsFixed(5)}-${point.longitude.toStringAsFixed(5)}',
      name: 'Đang tra tên địa điểm...',
      address:
          '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}',
      location: point,
      regionKey: 'custom',
    );
    _notify();

    final resolved = await routePlanner.reverseGeocode(point);
    if (_disposed || _tappedPlace == null) return;
    if (_tappedPlace!.location == point) {
      _tappedPlace = resolved;
      _isResolvingTappedPlace = false;
      _notify();
    }
  }

  void clearTappedPlace() {
    if (_tappedPlace == null) return;
    _tappedPlace = null;
    _isResolvingTappedPlace = false;
    _notify();
  }

  Future<void> routeToTappedPlace() async {
    final target = _tappedPlace;
    if (target == null) return;
    _tappedPlace = null;
    _isResolvingTappedPlace = false;
    await selectDestination(target);
  }

  void _wireLocationCallbacks() {
    locationService.onGpsWeakState = (weak) {
      if (_isGpsWeak == weak) return;
      _isGpsWeak = weak;
      if (weak) AppMonitor.gpsSignalWeak();
      _notify();
    };
    locationService.onRawFix = _rememberFix;
    locationService.onPosition = _handleGpsPosition;
  }

  void _rememberFix(Position pos) {
    _latestFix = pos;
    _latestFixAt = _now();
  }

  void _handleGpsPosition(Position pos) {
    if (_disposed) return;
    _currentPosition = pos;
    _rememberFix(pos);
    _userLocation = GeoPoint(latitude: pos.latitude, longitude: pos.longitude);
    _hasRealGpsFix = true;
    if (pos.heading.isFinite && pos.heading >= 0) {
      _userHeadingDeg = pos.heading;
    }

    if (_phase != P1NavigationPhase.navigating) {
      _notify();
      return;
    }

    if (!kIsWeb) tripSensors.onPosition(pos);
    final prevPos = _lastTripPos;
    if (prevPos != null) {
      final stepM = GeofenceEngine.haversineMeters(
        prevPos.latitude,
        prevPos.longitude,
        pos.latitude,
        pos.longitude,
      );
      if (stepM.isFinite && stepM > 0 && stepM <= 200) {
        _tripDistanceMeters += stepM;
      }
    }
    _lastTripPos = pos;
    _updateRemainingEstimate(pos);
    _updateTurnProgression(pos);

    final enrichedByManeuverId = {
      for (final c in activeTurnCues) c.maneuverId: c,
    };

    final liveHazards = offlineRoutes.hazards.isNotEmpty && !isDemoTrip
        ? offlineRoutes.hazards
        : [
            for (final h in activeHazards)
              HazardPoint(
                id: h.id,
                type: h.category.name,
                severity: h.severity,
                lat: h.location.latitude,
                lng: h.location.longitude,
                directionBearing: h.directionBearing,
                alertEligible: h.alertEligible,
                warningLabel: h.warningLabel,
                expiresAt: h.expiresAt,
              ),
          ];

    final liveCues = offlineRoutes.turnCues.isNotEmpty
        ? offlineRoutes.turnCues
        : [
            for (final c in activeTurnCues)
              TurnCuePoint(
                maneuverId: c.maneuverId,
                landmarkNameVi: c.landmarkNameVi,
                instructionVi: c.instructionVi,
                lat: c.location.latitude,
                lng: c.location.longitude,
                approachBearing: c.approachBearing,
                bearingToleranceDeg: c.bearingToleranceDeg,
              ),
          ];

    if (pos.speed >= _headingReliableFromMps && pos.heading.isFinite && pos.heading >= 0) {
      _travelHeadingDeg = pos.heading;
    }
    final alerts = geofenceEngine.evaluate(
      userLat: pos.latitude,
      userLng: pos.longitude,
      userHeading: _travelHeadingDeg ?? pos.heading,
      hazards: liveHazards,
      turnCues: liveCues,
      onApproachingTurn: (cue) {
        final enriched = enrichedByManeuverId[cue.maneuverId] ??
            EnrichedTurnCue.fromTurnCuePoint(cue);
        final dist = GeofenceEngine.haversineMeters(
          pos.latitude,
          pos.longitude,
          enriched.location.latitude,
          enriched.location.longitude,
        );
        landmarkCardController.onApproachingTurn(
          enriched,
          isOffline: isEffectivelyOffline,
          distanceMeters: dist,
        );
        if (_audioEnabled && !kIsWeb && cue.instructionVi.isNotEmpty) {
          audioService.enqueue(cue.instructionVi);
        }
      },
      onPassedTurn: (maneuverId) {
        landmarkCardController.onPassedTurn(maneuverId);
      },
      onPassedHazard: (hazard) {
        if (_hazardAlertsEnabled) _hazardToVerify = hazard;
      },
    );
    _askAboutPassedHazard(pos);

    for (final h in alerts) {
      if (_hazardAlertsEnabled && _audioEnabled && !kIsWeb) audioService.speakHazard(h);
    }

    final activeCue = landmarkCardController.state.activeCue;
    if (activeCue != null) {
      final dist = GeofenceEngine.haversineMeters(
        pos.latitude,
        pos.longitude,
        activeCue.location.latitude,
        activeCue.location.longitude,
      );
      landmarkCardController.updateDistance(activeCue.maneuverId, dist);
    }

    if (_hazardAlertsEnabled) {
      _updateApproachingHazardBanner(pos);
    } else {
      _approachingHazard = null;
    }
    _notify();
  }

  void _updateTurnProgression(Position pos) {
    final route = selectedRoute;
    if (route == null || route.maneuvers.isEmpty) return;

    // Advance maneuver index when the rider gets within 22m of the current turn.
    while (_currentManeuverIndex < route.maneuvers.length - 1) {
      final current = route.maneuvers[_currentManeuverIndex];
      final dist = GeofenceEngine.haversineMeters(
        pos.latitude,
        pos.longitude,
        current.location.latitude,
        current.location.longitude,
      );
      if (dist <= 22) {
        _currentManeuverIndex++;
      } else {
        break;
      }
    }

    final upcoming = route.maneuvers[_currentManeuverIndex];
    _distanceToNextManeuverMeters = GeofenceEngine.haversineMeters(
      pos.latitude,
      pos.longitude,
      upcoming.location.latitude,
      upcoming.location.longitude,
    );

    // Check rough off-route distance against polyline vertices (> 90m triggers reroute prompt).
    var minDist = double.infinity;
    for (final pt in route.geometry) {
      final d = GeofenceEngine.haversineMeters(
        pos.latitude,
        pos.longitude,
        pt.latitude,
        pt.longitude,
      );
      if (d < minDist) minDist = d;
    }
    _isOffRoute = minDist > 90;
  }

  /// Shows the "Vẫn còn / Đã hết" card once the bike is slow or standing, as long
  /// as a vote from here still counts.
  void _askAboutPassedHazard(Position pos) {
    final hazard = _hazardToVerify;
    if (hazard == null) return;
    final distanceM = GeofenceEngine.haversineMeters(
      pos.latitude,
      pos.longitude,
      hazard.lat,
      hazard.lng,
    );
    if (distanceM > _verifyWithinMeters) {
      _hazardToVerify = null;
    } else if (pos.speed < _verifyBelowMps) {
      _hazardToVerify = null;
      _recentlyPassedHazard = hazard;
    }
  }

  void _updateRemainingEstimate(Position pos) {
    final route = selectedRoute;
    if (route == null) return;
    final straight = GeofenceEngine.haversineMeters(
      pos.latitude,
      pos.longitude,
      route.destination.location.latitude,
      route.destination.location.longitude,
    );
    _remainingDistanceMeters = math.min(straight, route.distanceMeters * 1.5);
    final avgSpeedMps = pos.speed > 2.5 ? pos.speed : 6.0;
    _remainingDurationSeconds = (_remainingDistanceMeters / avgSpeedMps).round();
  }

  void _updateApproachingHazardBanner(Position pos) {
    ApproachingHazardNotice? closest;
    for (final h in activeHazards) {
      if (!h.alertEligible) continue;
      final dist = GeofenceEngine.haversineMeters(
        pos.latitude,
        pos.longitude,
        h.location.latitude,
        h.location.longitude,
      );
      if (dist > 100 || dist < 5) continue;
      final bearing = GeofenceEngine.bearingDegrees(
        pos.latitude,
        pos.longitude,
        h.location.latitude,
        h.location.longitude,
      );
      final diff = GeofenceEngine.angularDifference(pos.heading, bearing);
      if (diff <= 50 && (closest == null || dist < closest.distanceMeters)) {
        closest = ApproachingHazardNotice(hazard: h, distanceMeters: dist);
      }
    }
    _approachingHazard = closest;
  }

  void _onOfflineRouteChanged() {
    if (_disposed) return;
    landmarkCardController.onConnectivityChanged(isOffline: isEffectivelyOffline);
    _notify();
  }

  Future<void> loadViewportHazards(GeoBounds bounds) async {
    if (_isSimulatedOffline) {
      _viewportError = 'Đang ngoại tuyến — không thể tải điểm nguy hiểm mới.';
      _notify();
      return;
    }
    _isLoadingViewport = true;
    _viewportError = null;
    _notify();
    try {
      final list = await catalogAdapter.fetchViewportHazards(
        bounds,
        dataMode: env.dataMode,
      );
      if (_disposed) return;
      _viewportHazards = list;
    } on Object {
      if (_disposed) return;
      _viewportError = 'Không tải được dữ liệu nguy hiểm. Nhấn thử lại khi có mạng.';
    } finally {
      if (!_disposed) {
        _isLoadingViewport = false;
        _notify();
      }
    }
  }

  /// Validates and runs destination search with 350ms debounce and stale-result dropping.
  Future<void> searchDestination(String rawQuery, {bool immediate = false}) {
    _searchQuery = rawQuery;
    _searchError = null;
    final seq = ++_searchSeq;
    _searchDebounce?.cancel();
    _searchDebounce = null;
    final previous = _searchCompleter;
    if (previous != null && !previous.isCompleted) {
      previous.complete();
    }
    _searchCompleter = null;

    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) {
      _searchResults = routePlanner.pilotPresets;
      _isSearching = false;
      _notify();
      return Future.value();
    }
    if (trimmed.length < 2) {
      _searchResults = const [];
      _searchError = 'Nhập ít nhất 2 ký tự để tìm điểm đến.';
      _isSearching = false;
      _notify();
      return Future.value();
    }

    _isSearching = true;
    _notify();

    if (immediate) {
      return _executeSearch(trimmed, seq);
    }

    final completer = Completer<void>();
    _searchCompleter = completer;
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      _searchDebounce = null;
      _executeSearch(trimmed, seq).whenComplete(() {
        if (!completer.isCompleted) completer.complete();
        if (identical(_searchCompleter, completer)) _searchCompleter = null;
      });
    });
    return completer.future;
  }

  Future<void> _executeSearch(String trimmed, int seq) async {
    try {
      final matches = await routePlanner.searchDestinations(trimmed);
      if (_disposed || seq != _searchSeq) return;
      _searchResults = matches;
    } on Object {
      if (_disposed || seq != _searchSeq) return;
      _searchError = 'Lỗi kết nối khi tìm địa điểm. Hãy chọn tuyến mẫu bên dưới.';
    } finally {
      if (!_disposed && seq == _searchSeq) {
        _isSearching = false;
        _notify();
      }
    }
  }

  /// Plans primary + alternative route and loads hazard & landmark preview from P5/Mock.
  Future<void> selectDestination(DestinationPlace destination) async {
    _leaveDemoTrip();
    _tappedPlace = null;
    _isResolvingTappedPlace = false;
    _selectedDestination = destination;
    _phase = P1NavigationPhase.routePreview;
    _routeOptions = const [];
    _selectedRouteIndex = 0;
    _previewSnapshots.clear();
    _routeError = null;
    _isLoadingRoutes = true;
    _notify();

    final origin = destination.regionKey == 'dhqg' && !_hasRealGpsFix
        ? StreetEyePilotData.defaultDhqgOrigin
        : _userLocation;

    try {
      final routes = await routePlanner.planRoutes(
        origin: origin,
        originLabel: _hasRealGpsFix
            ? 'Vị trí hiện tại của bạn (GPS)'
            : (destination.regionKey == 'dhqg'
                ? 'Đầu tuyến ĐHQG TP.HCM'
                : 'Điểm xuất phát mặc định (Quận 10)'),
        destination: destination,
        dataMode: env.dataMode,
      );
      if (_disposed) return;
      if (routes.isEmpty) {
        _routeError = 'Không tìm thấy lộ trình phù hợp tới điểm đến này.';
        _isLoadingRoutes = false;
        _notify();
        return;
      }
      _routeOptions = routes;
      _selectedRouteIndex = 0;
      _isLoadingRoutes = false;
      _notify();

      await _loadPreviewSnapshots(routes);
    } on Object {
      if (_disposed) return;
      _isLoadingRoutes = false;
      _routeError = 'Không tính được lộ trình. Vui lòng kiểm tra mạng và thử lại.';
      _notify();
    }
  }

  /// Opens the preview of the demo trip. Its route is fixed, so it needs neither
  /// GPS nor the routing server.
  Future<void> selectDemoTrip(DemoTrip trip) async {
    if (!canRunDemoTrip) return;
    _beforeDemo ??= (
      position: _currentPosition,
      latestFix: _latestFix,
      latestFixAt: _latestFixAt,
      userLocation: _userLocation,
      hasRealGpsFix: _hasRealGpsFix,
    );
    _demoTrip = trip;
    _currentPosition = null;
    _latestFix = null;
    _latestFixAt = null;
    _userLocation = trip.route.geometry.first;
    _tappedPlace = null;
    _isResolvingTappedPlace = false;
    _selectedDestination = trip.route.destination;
    _phase = P1NavigationPhase.routePreview;
    _routeOptions = [trip.route];
    _selectedRouteIndex = 0;
    _previewSnapshots.clear();
    _isLoadingRoutes = false;
    await _loadPreviewSnapshots(_routeOptions);
  }

  void _leaveDemoTrip() {
    final before = _beforeDemo;
    if (before == null) return;
    _demoTrip = null;
    _beforeDemo = null;
    _currentPosition = before.position;
    _latestFix = before.latestFix;
    _latestFixAt = before.latestFixAt;
    _userLocation = before.userLocation;
    _hasRealGpsFix = before.hasRealGpsFix;
  }

  Future<void> _recordDemoBump(Position pos) => contributions.recordBump(
        BumpCandidate(
          id: newEventId(),
          observedAt: pos.timestamp.toUtc(),
          latitude: pos.latitude,
          longitude: pos.longitude,
          accuracyM: pos.accuracy,
          headingDeg: pos.heading,
          speedKmh: pos.speed * 3.6,
          peakG: 2.9,
        ),
        tripId: _activeTripId ?? ContributionRepository.manualTripId,
      );

  Future<void> retryRoutePreview() async {
    final demo = _demoTrip;
    if (demo != null) return selectDemoTrip(demo);
    final dest = _selectedDestination;
    if (dest != null) await selectDestination(dest);
  }

  Future<void> _loadPreviewSnapshots(List<PlannedRouteOption> routes) async {
    _isLoadingPreviewSnapshot = true;
    _routeError = null;
    _notify();

    for (final route in routes) {
      if (_isSimulatedOffline) {
        _previewSnapshots[route.id] = EnrichedSnapshotData(
          hazards: const [],
          turnCues: [
            for (final m in route.maneuvers)
              EnrichedTurnCue(
                maneuverId: m.maneuverId,
                landmarkNameVi: m.roadName ?? m.direction.labelVi,
                instructionVi: m.instructionVi,
                location: m.location,
                approachBearing: m.approachBearing ?? 0,
                exitBearing: m.exitBearing,
                roadName: m.roadName,
                serverFallbackReason: LandmarkFallbackReason.offlineNoImage,
              ),
          ],
          cueFallbackReasons: const {},
          warnings: const ['NO_OFFLINE_IMAGE'],
        );
        continue;
      }

      if (route.distanceMeters > 50000) {
        _routeError =
            'Tuyến dài hơn 50 km — hiển thị dẫn đường cơ bản (máy chủ cảnh báo hỗ trợ tối đa 50 km).';
        continue;
      }

      try {
        final data = await catalogAdapter.fetchRoutePreviewData(
          route,
          requestOnlineImages: true,
        );
        if (_disposed) return;
        _previewSnapshots[route.id] = data;
      } on Object {
        if (_disposed) return;
        _routeError =
            'Không tải được danh sách điểm nguy hiểm từ máy chủ (Render có thể đang khởi động lại). Bạn vẫn có thể thử lại hoặc bắt đầu dẫn đường.';
      }
    }

    if (!_disposed) {
      _isLoadingPreviewSnapshot = false;
      _notify();
    }

    if (!env.useMockData && routes.isNotEmpty) {
      _enrichedRouteIds.clear();
      unawaited(_enrichRouteLandmarkPhotos(routes.first));
    }
  }

  final Set<String> _enrichedRouteIds = {};

  Future<void> _enrichRouteLandmarkPhotos(PlannedRouteOption route) async {
    if (_enrichedRouteIds.contains(route.id)) return;
    _enrichedRouteIds.add(route.id);

    final baseSnapshot = _previewSnapshots[route.id] ??
        EnrichedSnapshotData(
          hazards: const [],
          turnCues: [
            for (final m in route.maneuvers)
              EnrichedTurnCue(
                maneuverId: m.maneuverId,
                landmarkNameVi: m.roadName ?? m.direction.labelVi,
                instructionVi: m.instructionVi,
                location: m.location,
                approachBearing: m.approachBearing ?? 0,
                exitBearing: m.exitBearing,
                roadName: m.roadName,
              ),
          ],
          cueFallbackReasons: const {},
          warnings: const [],
        );

    void mergeCues(List<EnrichedTurnCue> cues) {
      if (_disposed) return;
      final current = _previewSnapshots[route.id] ?? baseSnapshot;
      _previewSnapshots[route.id] = EnrichedSnapshotData(
        hazards: current.hazards,
        turnCues: cues,
        cueFallbackReasons: current.cueFallbackReasons,
        warnings: current.warnings,
        skippedMalformedHazards: current.skippedMalformedHazards,
        skippedMalformedCues: current.skippedMalformedCues,
      );
      _notify();
    }

    _isEnrichingLandmarkPhotos = true;
    _notify();
    try {
      final enrichedCues = await _photoEnricher.enrichRouteCues(
        route: route,
        existingCues: baseSnapshot.turnCues,
        isOffline: isEffectivelyOffline,
        onBatchUpdate: mergeCues,
      );
      mergeCues(enrichedCues);
    } finally {
      if (!_disposed) {
        _isEnrichingLandmarkPhotos = false;
        _notify();
      }
    }
  }

  void selectRouteOption(int index) {
    if (index < 0 || index >= _routeOptions.length) return;
    _selectedRouteIndex = index;
    _notify();
    if (!env.useMockData) {
      unawaited(_enrichRouteLandmarkPhotos(_routeOptions[index]));
    }
  }

  void swapToAlternativeRoute() {
    if (_routeOptions.length < 2) return;
    _selectedRouteIndex = _selectedRouteIndex == 0 ? 1 : 0;
    _notify();
    if (!env.useMockData) {
      unawaited(_enrichRouteLandmarkPhotos(_routeOptions[_selectedRouteIndex]));
    }
  }

  void setAudioEnabled(bool enabled) {
    _audioEnabled = enabled;
    final prefs = preferences;
    if (prefs != null) unawaited(prefs.setVoiceAlertsEnabled(enabled));
    _notify();
  }

  void toggleAudio() => setAudioEnabled(!_audioEnabled);

  void setHazardAlertsEnabled(bool enabled) {
    _hazardAlertsEnabled = enabled;
    if (!enabled) {
      _approachingHazard = null;
      _recentlyPassedHazard = null;
      _hazardToVerify = null;
    }
    final prefs = preferences;
    if (prefs != null) unawaited(prefs.setHazardAlertsEnabled(enabled));
    _notify();
  }

  /// Starts active navigation mode: triggers P4 offline cache + bump recorder + live GPS.
  Future<void> startNavigation({bool allowWithoutGps = false}) async {
    final route = selectedRoute;
    if (route == null) return;
    final demo = _demoTrip;

    if (!allowWithoutGps && demo == null && !kIsWeb && !permissionController.isGranted) {
      final result = await permissionController.requestForNavigation();
      if (result != LocationPermissionPhase.granted && !env.devSimulationEnabled) {
        return;
      }
    }

    _phase = P1NavigationPhase.navigating;
    _isFollowingUser = true;
    _isOffRoute = false;
    _currentManeuverIndex = 0;
    _approachingHazard = null;
    _recentlyPassedHazard = null;
    _remainingDistanceMeters = route.distanceMeters;
    _remainingDurationSeconds = route.durationSeconds;
    if (!_hasRealGpsFix || demo != null) {
      _userLocation = route.geometry.first;
    }
    _distanceToNextManeuverMeters = route.maneuvers.isNotEmpty
        ? GeofenceEngine.haversineMeters(
            _userLocation.latitude,
            _userLocation.longitude,
            route.maneuvers.first.location.latitude,
            route.maneuvers.first.location.longitude,
          )
        : null;
    landmarkCardController.reset();
    geofenceEngine.reset();
    _hazardToVerify = null;
    _travelHeadingDeg = null;
    _tripStartedAt = DateTime.now().toUtc();
    _tripDistanceMeters = 0;
    _lastTripPos = null;
    // The demo trip leaves the sensors off: moving the phone is not a bump.
    _activeTripId = !kIsWeb && demo == null ? tripSensors.startTrip() : newEventId();
    _notify();

    if (!kIsWeb) {
      if (!env.useMockData && !_isSimulatedOffline && route.distanceMeters <= 50000) {
        unawaited(offlineRoutes.startRoute(route.toRouteRequest()));
        unawaited(_prefetchOnlineLandmarkImages(activeTurnCues));
      }
      if (demo != null || permissionController.isGranted) {
        final ride = demo == null
            ? null
            : DemoRide(demo, onBump: (pos) => unawaited(_recordDemoBump(pos)));
        await locationService.start(simulated: ride?.positions);
        _isTrackingGps = true;
      }
    } else {
      // Live browser geolocation stream on Web preview.
      await _webPositionSub?.cancel();
      try {
        _webPositionSub = Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 5,
          ),
        ).listen(_handleGpsPosition, onError: (_) {});
        _isTrackingGps = true;
      } on Object {
        _isTrackingGps = false;
      }
    }

    await _setWakelock(true);
    _notify();
  }

  /// Recalculates route from current real GPS when rider goes off-route.
  Future<void> rerouteFromCurrentPosition() async {
    final dest = _selectedDestination;
    if (dest == null) return;
    _isOffRoute = false;
    _notify();

    final routes = await routePlanner.planRoutes(
      origin: _userLocation,
      originLabel: 'Vị trí hiện tại của bạn (GPS)',
      destination: dest,
      dataMode: env.dataMode,
    );
    if (_disposed || routes.isEmpty) return;
    final firstRoute = routes.first;
    _routeOptions = routes;
    _selectedRouteIndex = 0;
    _currentManeuverIndex = 0;
    _approachingHazard = null;
    _recentlyPassedHazard = null;
    landmarkCardController.reset();
    _remainingDistanceMeters = firstRoute.distanceMeters;
    _remainingDurationSeconds = firstRoute.durationSeconds;
    _distanceToNextManeuverMeters = firstRoute.maneuvers.isNotEmpty
        ? GeofenceEngine.haversineMeters(
            _userLocation.latitude,
            _userLocation.longitude,
            firstRoute.maneuvers.first.location.latitude,
            firstRoute.maneuvers.first.location.longitude,
          )
        : firstRoute.distanceMeters;
    if (!kIsWeb && !env.useMockData && !_isSimulatedOffline && firstRoute.distanceMeters <= 50000) {
      unawaited(offlineRoutes.startRoute(firstRoute.toRouteRequest()));
    }
    _notify();
    await _loadPreviewSnapshots(routes);
  }

  /// Supplements Mapillary/online images when online without writing to SQLite.
  Future<void> _prefetchOnlineLandmarkImages(List<EnrichedTurnCue> cues) async {
    final landmarkIds = <String>{
      for (final c in cues)
        if (c.landmarkId != null && c.images.isEmpty) c.landmarkId!,
    };
    for (final landmarkId in landmarkIds) {
      try {
        final byCueId = await catalogAdapter.fetchOnlineLandmarkImages(
          landmarkId,
          dataMode: env.dataMode,
        );
        if (_disposed) return;
        _onlineLandmarkImagesByCueId.addAll(byCueId);
        _notify();
      } on Object {
        // Non-fatal: Turn Landmark Card falls back to text guidance automatically.
      }
    }
  }

  /// Ends active navigation cleanly and releases wakelock/GPS/cache.
  Future<void> exitNavigation({bool keepPreview = false}) async {
    landmarkCardController.reset();
    _approachingHazard = null;
    _recentlyPassedHazard = null;
    _isOffRoute = false;
    _isFollowingUser = true;
    await _setWakelock(false);

    await _webPositionSub?.cancel();
    _webPositionSub = null;
    if (_isTrackingGps && !kIsWeb) {
      await locationService.stop();
    }
    _isTrackingGps = false;

    if (!kIsWeb) {
      await tripSensors.endTrip();
      if (offlineRoutes.route != null) {
        await offlineRoutes.endRoute();
      }
    }

    final tripId = _activeTripId;
    final startedAt = _tripStartedAt;
    final distanceM = _tripDistanceMeters;
    final destinationLabel = _selectedDestination?.name;
    _activeTripId = null;
    _tripStartedAt = null;
    _tripDistanceMeters = 0;
    _lastTripPos = null;
    if (tripHistory != null && tripId != null && startedAt != null) {
      try {
        final bumpCount = await tripHistory!.bumpCountForTrip(tripId);
        await tripHistory!.recordTrip(
          TripRecord(
            tripId: tripId,
            startedAt: startedAt,
            endedAt: DateTime.now().toUtc(),
            distanceM: distanceM,
            bumpCount: bumpCount,
            destinationLabel: destinationLabel,
          ),
        );
      } on Object {
        // Non-fatal: do not block leaving navigation if trip summary write fails.
      }
    }

    _phase = keepPreview && _routeOptions.isNotEmpty
        ? P1NavigationPhase.routePreview
        : P1NavigationPhase.explore;
    if (_phase == P1NavigationPhase.explore) _leaveDemoTrip();
    _notify();
  }

  void backToExplore() {
    _phase = P1NavigationPhase.explore;
    _leaveDemoTrip();
    _routeError = null;
    _notify();
  }

  void onUserPannedMap() {
    if (_isFollowingUser) {
      _isFollowingUser = false;
      _notify();
    }
  }

  void recenterCamera() {
    _isFollowingUser = true;
    _cameraMoveVersion++;
    _notify();
  }

  /// Handles Android background/foreground transitions properly.
  Future<void> onAppLifecycleChanged(bool isResumed) async {
    if (isResumed) {
      await permissionController.checkStatus();
      if (!kIsWeb) unawaited(contributions.flush());
      if (_phase == P1NavigationPhase.navigating) {
        await _setWakelock(true);
      }
    } else {
      await _setWakelock(false);
    }
  }

  Future<void> _setWakelock(bool enabled) async {
    try {
      await onWakelockToggle?.call(enabled);
    } on Object {
      // Ignore wakelock platform errors in headless/web/test environments.
    }
  }

  // ---------------------------------------------------------------------------
  // Dev Simulation actions (guarded by StreetEyeEnv.devSimulationEnabled)
  // ---------------------------------------------------------------------------

  Future<void> devSimulateSelectAndNavigate(String regionKey) async {
    if (!env.devSimulationEnabled) return;
    final target = routePlanner.pilotPresets.firstWhere(
      (p) => p.regionKey == regionKey,
      orElse: () => routePlanner.pilotPresets.first,
    );
    await selectDestination(target);
    await startNavigation(allowWithoutGps: true);
  }

  void devSimulateApproachingTurn({
    required bool withPhoto,
    bool brokenImageUrl = false,
  }) {
    if (!env.devSimulationEnabled) return;
    final cueLocation = nextManeuver?.location ?? _userLocation;
    final expiresAt = DateTime.now().toUtc().add(const Duration(hours: 1));
    final simulatedCue = EnrichedTurnCue(
      maneuverId: 'qa-turn-${withPhoto ? (brokenImageUrl ? 'broken' : 'photo') : 'text'}',
      cueId: 'qa-cue-1',
      landmarkId: 'qa-lm-1',
      landmarkNameVi: 'Cây xăng Petrolimex bên phải',
      instructionVi: 'Rẽ ngay sau cây xăng bên phải',
      location: cueLocation,
      approachBearing: 0,
      exitBearing: 90,
      roadName: nextManeuver?.roadName ?? 'Tô Hiến Thành',
      images: !withPhoto
          ? const []
          : [
              LandmarkImageInfo(
                imageId: brokenImageUrl ? 'dev-broken-img' : 'dev-valid-img',
                source: LandmarkImageSource.teamSeed,
                url: brokenImageUrl
                    ? 'https://invalid.streeteye.local/does-not-exist.jpg'
                    : 'asset://assets/images/landmark_petrolimex_q10.png',
                attribution: '© Mapillary · minh họa',
                urlExpiresAt: expiresAt,
                offlineAllowed: false,
              ),
            ],
      serverFallbackReason:
          withPhoto ? null : LandmarkFallbackReason.missingImage,
    );

    landmarkCardController.reset();
    landmarkCardController.onApproachingTurn(
      simulatedCue,
      isOffline: isEffectivelyOffline,
      distanceMeters: 90,
    );
    if (_audioEnabled && !kIsWeb) {
      audioService.enqueue(simulatedCue.instructionVi);
    }
    _notify();
  }

  /// Drops sample verified & unverified hazard pins along the active route for QA inspection,
  /// complete with bundled HCMC reference hazard photos.
  void devInjectSampleHazardsOnRoute() {
    if (!env.devSimulationEnabled) return;
    final route = selectedRoute;
    final geom = route?.geometry;
    if (geom != null && geom.length >= 3) {
      final p1 = geom[(geom.length * 0.25).floor()];
      final p2 = geom[(geom.length * 0.55).floor()];
      final p3 = geom[(geom.length * 0.80).floor()];
      String roadNear(GeoPoint pt, String fallback) {
        final ms = route?.maneuvers ?? const <RouteManeuver>[];
        RouteManeuver? best;
        var bestDist = double.infinity;
        for (final m in ms) {
          if (m.roadName == null || m.roadName!.isEmpty) continue;
          final d = GeofenceEngine.haversineMeters(
            pt.latitude,
            pt.longitude,
            m.location.latitude,
            m.location.longitude,
          );
          if (d < bestDist) {
            bestDist = d;
            best = m;
          }
        }
        return best != null ? 'Gần ${best.roadName}' : fallback;
      }

      final destLabel = selectedDestination?.name;
      _devSimulatedHazards = [
        EnrichedHazard(
          id: 'qa-pothole-1',
          category: HazardCategory.pothole,
          severity: 'high',
          location: p1,
          alertEligible: true,
          status: 'active',
          roadRef: roadNear(
            p1,
            route?.summaryNote ?? 'Trên tuyến',
          ),
          confidenceScore: 86,
          photos: const [
            HazardEvidencePhoto(
              reportId: 'qa-pothole-1',
              photoNo: 1,
              url: 'asset://assets/images/hazard_pothole_hcmc.png',
              caption: 'Ảnh minh họa hiện trường · mẫu kiểm thử',
            ),
          ],
        ),
        EnrichedHazard(
          id: 'qa-roadwork-1',
          category: HazardCategory.roadwork,
          severity: 'medium',
          location: p2,
          alertEligible: true,
          status: 'pending',
          warningLabel: 'unverified',
          roadRef: roadNear(p2, 'Đoạn giữa tuyến'),
          photos: const [
            HazardEvidencePhoto(
              reportId: 'qa-roadwork-1',
              photoNo: 1,
              url: 'asset://assets/images/hazard_roadwork_hcmc.png',
              caption: 'Ảnh minh họa hiện trường · mẫu kiểm thử',
            ),
          ],
        ),
        EnrichedHazard(
          id: 'qa-flood-1',
          category: HazardCategory.flood,
          severity: 'high',
          location: p3,
          alertEligible: true,
          status: 'active',
          roadRef: roadNear(
            p3,
            destLabel != null ? 'Trên tuyến đến $destLabel' : 'Gần điểm đến',
          ),
          confidenceScore: 79,
          photos: const [
            HazardEvidencePhoto(
              reportId: 'qa-flood-1',
              photoNo: 1,
              url: 'asset://assets/images/hazard_flood_hcmc.png',
              caption: 'Ảnh minh họa hiện trường · mẫu kiểm thử',
            ),
          ],
        ),
      ];
    } else {
      _devSimulatedHazards = MockStreetEyeCatalogAdapter.q10PrimaryHazards;
    }
    _notify();
  }

  void devClearApproachingHazard() {
    if (!env.devSimulationEnabled) return;
    _approachingHazard = null;
    _notify();
  }

  void devSimulatePassedTurn() {
    if (!env.devSimulationEnabled) return;
    final id = landmarkCardController.state.activeCue?.maneuverId;
    if (id != null) {
      landmarkCardController.onPassedTurn(id);
    }
  }

  void devSimulateApproachingHazard({
    required double distanceMeters,
    HazardCategory category = HazardCategory.pothole,
  }) {
    if (!env.devSimulationEnabled) return;
    final hazard = EnrichedHazard(
      id: 'qa-hazard-${category.name}',
      category: category,
      severity: 'high',
      location: _userLocation,
      alertEligible: true,
      status: 'active',
      roadRef: nextManeuver?.roadName ?? 'Tô Hiến Thành',
      confidenceScore: 84,
    );
    if (!_hazardAlertsEnabled) return;
    _approachingHazard = ApproachingHazardNotice(
      hazard: hazard,
      distanceMeters: distanceMeters,
    );
    if (_audioEnabled && !kIsWeb) {
      audioService.speakHazard(HazardPoint(
        id: hazard.id,
        type: hazard.category.name,
        severity: hazard.severity,
        lat: hazard.location.latitude,
        lng: hazard.location.longitude,
        alertEligible: true,
      ));
    }
    _notify();
  }

  void devToggleSimulatedOffline() {
    if (!env.devSimulationEnabled) return;
    _isSimulatedOffline = !_isSimulatedOffline;
    landmarkCardController.onConnectivityChanged(isOffline: isEffectivelyOffline);
    _notify();
  }

  void devToggleSimulatedGpsWeak() {
    if (!env.devSimulationEnabled) return;
    _isGpsWeak = !_isGpsWeak;
    _notify();
  }

  void clearRecentlyPassedHazard() {
    if (_recentlyPassedHazard == null) return;
    _recentlyPassedHazard = null;
    _notify();
  }

  void devSimulatePassedHazardForVerification() {
    if (!env.devSimulationEnabled) return;
    _recentlyPassedHazard = HazardPoint(
      id: 'qa-verify-${DateTime.now().millisecondsSinceEpoch}',
      type: 'pothole',
      severity: 'high',
      lat: _userLocation.latitude,
      lng: _userLocation.longitude,
      alertEligible: true,
    );
    _notify();
  }

  Future<void> devSimulateBumpForPostRide() async {
    if (!env.devSimulationEnabled) return;
    await contributions.recordBump(
      BumpCandidate(
        id: newEventId(),
        observedAt: DateTime.now().toUtc(),
        latitude: _userLocation.latitude,
        longitude: _userLocation.longitude,
        accuracyM: 6,
        headingDeg: _userHeadingDeg,
        speedKmh: 24,
        peakG: 2.9,
      ),
      tripId: _activeTripId ?? ContributionRepository.manualTripId,
    );
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _searchDebounce?.cancel();
    if (_searchCompleter != null && !_searchCompleter!.isCompleted) {
      _searchCompleter!.complete();
    }
    offlineRoutes.removeListener(_onOfflineRouteChanged);
    unawaited(_webPositionSub?.cancel());
    unawaited(_setWakelock(false));
    routePlanner.close();
    catalogAdapter.close();
    _photoEnricher.close();
    super.dispose();
  }
}
