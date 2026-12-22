import 'dart:async';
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
  });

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

  ClientConfig _clientConfig = const ClientConfig();
  bool _bootstrapped = false;

  ClientConfig get clientConfig => _clientConfig;
  Duration get quickFlagTimeout =>
      Duration(seconds: _clientConfig.experimental.quickFlagTimeoutSeconds.clamp(1, 30));

  /// Non-blocking startup sequence:
  /// restores session, loads outbox, loads cached route (without turning on GPS),
  /// and fetches server limits from `GET /api/v1/config`.
  Future<void> bootstrap() async {
    if (_bootstrapped) return;
    _bootstrapped = true;

    unawaited(_loadClientConfig());
    final restoreRoute = routes.restore().then((found) {
      if (found) trip.markRestoredRouteAvailable();
    });
    final startQueue = contributions.start();
    await Future.wait([restoreRoute, startQueue]);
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
    trip.dispose();
    routes.dispose();
    bumps.dispose();
    contributions.dispose();
    mapService.dispose();
    adminApi.close();
    supabaseAuth?.dispose();
  }
}
