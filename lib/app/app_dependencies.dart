import 'dart:async';
import 'package:flutter/foundation.dart';
import '../features/b_map/area_hazards_controller.dart';
import '../features/c_navigation/trip_controller.dart';
import '../services/auth/api_session.dart';
import '../services/auth/session_store.dart';
import '../services/auth/supabase_session_provider.dart';
import '../services/contributions/contribution_repository.dart';
import '../services/contributions/contribution_store.dart';
import '../services/maps/map_models.dart';
import '../services/maps/backend_map_service.dart';
import '../services/maps/map_service.dart';
import '../services/maps/sample_map_service.dart';
import '../services/offline/offline_route_repository.dart';
import '../services/offline/route_cache_store.dart';
import '../services/offline/route_snapshot.dart';
import '../services/offline/streeteye_api.dart';
import '../services/prefs/app_prefs_store.dart';
import '../services/radar/audio_radar_service.dart';
import '../services/radar/location_service.dart';
import '../services/radar/permissions_service.dart';
import '../services/sensors/bump_recorder.dart';
import '../services/telemetry/diagnostics_log.dart';
import 'app_config.dart';

/// Holds every service instance for the app lifecycle.
///
/// Gives each repository its own [StreetEyeApi] client so disposing one
/// repository never closes another repository's HTTP client.
class AppDependencies {
  AppDependencies({
    required this.config,
    required this.diagnostics,
    required this.permissions,
    required this.sessionProvider,
    required this.adminApi,
    required this.mapService,
    required this.routes,
    required this.contributions,
    required this.bumps,
    required this.location,
    required this.audio,
    required this.trip,
    this.supabaseAuth,
    AppPrefsStore? prefs,
    AreaHazardsController? areaHazards,
  })  : prefs = prefs ?? AppPrefsStore(),
        areaHazards = areaHazards ??
            AreaHazardsController(api: adminApi, dataMode: config.dataMode);

  factory AppDependencies.fromConfig(AppConfig config) {
    final diagnostics = DiagnosticsLog();
    final SupabaseSessionProvider? supabaseAuth = config.hasSupabase
        ? SupabaseSessionProvider(
            supabaseUrl: config.supabaseUrl,
            publishableKey: config.supabasePublishableKey,
            store: SessionStore(),
          )
        : null;
    final SessionProvider sessions = supabaseAuth ??
        FixedTokenSessionProvider.fromJwt(config.devAccessToken) ??
        const NoSessionProvider();

    final routeApi = StreetEyeApi(baseUrl: config.apiBaseUrl, diagnostics: diagnostics);
    final contributionApi = StreetEyeApi(baseUrl: config.apiBaseUrl, diagnostics: diagnostics);
    final adminApi = StreetEyeApi(baseUrl: config.apiBaseUrl, diagnostics: diagnostics);
    final areaApi = StreetEyeApi(baseUrl: config.apiBaseUrl, diagnostics: diagnostics);

    final routes = OfflineRouteRepository(
      api: routeApi,
      store: RouteCacheStore(),
    );
    final contributions = ContributionRepository(
      api: contributionApi,
      store: ContributionStore(),
      sessions: sessions,
      dataMode: config.dataMode,
    );
    final bumps = BumpRecorder(onBump: contributions.recordBump);
    final location = LocationService();
    final audio = RadarAudioAdapter(AudioRadarService());
    final mapService = config.useBackendMaps
        ? BackendMapService(
            baseUrl: config.apiBaseUrl,
            diagnostics: diagnostics,
            // Search and routing work without tiles; say so instead of claiming an online map.
            tileStatus: config.tileUrlTemplate == null ? MapTileStatus.sampleFallback : MapTileStatus.ready,
          )
        : SampleMapService();

    final trip = TripController(
      mapService: mapService,
      routes: routes,
      location: location,
      bumps: bumps,
      audio: audio,
      dataMode: config.dataMode,
    );

    return AppDependencies(
      config: config,
      diagnostics: diagnostics,
      permissions: const DevicePermissionService(),
      sessionProvider: sessions,
      supabaseAuth: supabaseAuth,
      adminApi: adminApi,
      mapService: mapService,
      routes: routes,
      contributions: contributions,
      bumps: bumps,
      location: location,
      audio: audio,
      trip: trip,
      prefs: AppPrefsStore(),
      areaHazards: AreaHazardsController(api: areaApi, dataMode: config.dataMode),
    );
  }

  final AppConfig config;
  final DiagnosticsLog diagnostics;
  final PermissionService permissions;
  final SessionProvider sessionProvider;
  final SupabaseSessionProvider? supabaseAuth;
  final StreetEyeApi adminApi;
  final MapService mapService;
  final OfflineRouteRepository routes;
  final ContributionRepository contributions;
  final BumpRecorder bumps;
  final LocationService location;
  final TripAudio audio;
  final TripController trip;
  final AppPrefsStore prefs;
  final AreaHazardsController areaHazards;

  /// Signals when startup flags (A1 onboarding + initial location status) are ready.
  final ValueNotifier<bool> startupReady = ValueNotifier<bool>(false);
  AppPermissionStatus? _initialLocationStatus;
  AppPermissionStatus? get initialLocationStatus => _initialLocationStatus;

  ClientConfig _clientConfig = const ClientConfig();
  bool _bootstrapped = false;

  ClientConfig get clientConfig => _clientConfig;
  Duration get quickFlagTimeout =>
      Duration(seconds: _clientConfig.experimental.quickFlagTimeoutSeconds.clamp(1, 30));

  /// Non-blocking startup sequence:
  /// loads local flags (A1) and initial location status, restores session,
  /// loads outbox, loads cached route (without turning on GPS), and fetches
  /// server limits from `GET /api/v1/config`.
  Future<void> bootstrap() async {
    if (_bootstrapped) return;
    _bootstrapped = true;

    await Future.wait([
      _loadPrefs(),
      _loadInitialPermission(),
    ]);
    trip.setAudioMuted(!prefs.voiceEnabled);
    trip.setAlertDistanceMeters(prefs.alertDistanceMeters.toDouble());
    trip.setAutoBumpDetect(prefs.autoBumpDetect);
    startupReady.value = true;

    unawaited(_loadClientConfig());
    final restoreRoute = routes.restore().then((found) {
      if (found) trip.markRestoredRouteAvailable();
    });
    final startQueue = contributions.start();
    await Future.wait([restoreRoute, startQueue]);
  }

  Future<void> _loadPrefs() async {
    try {
      await prefs.load();
    } on Exception {
      // Fall back to showing A1/A2 if prefs storage fails to open.
    }
  }

  Future<void> _loadInitialPermission() async {
    try {
      _initialLocationStatus = await permissions.locationWhenInUseStatus();
    } on Exception {
      _initialLocationStatus = AppPermissionStatus.denied;
    }
  }

  Future<void> _loadClientConfig() async {
    try {
      final result = await adminApi.getConfig();
      _clientConfig = result.data;
      routes.routeLimits = result.data.limits;
    } on Exception {
      // Keep safe defaults when offline or backend is sleeping.
    }
  }

  void dispose() {
    startupReady.dispose();
    areaHazards.dispose();
    trip.dispose();
    routes.dispose();
    bumps.dispose();
    contributions.dispose();
    mapService.dispose();
    adminApi.close();
    supabaseAuth?.dispose();
    unawaited(prefs.close());
  }
}
