import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:streeteye_test/config/streeteye_env.dart';
import 'package:streeteye_test/models/p1_hazard_models.dart';
import 'package:streeteye_test/models/p1_route_models.dart';
import 'package:streeteye_test/services/adapters/route_planner_service.dart';
import 'package:streeteye_test/services/adapters/snapshot_enrichment_adapter.dart';
import 'package:streeteye_test/services/adapters/streeteye_catalog_adapter.dart';
import 'package:streeteye_test/services/auth/api_session.dart';
import 'package:streeteye_test/services/contributions/contribution_repository.dart';
import 'package:streeteye_test/services/offline/hazard_cache_repository.dart';
import 'package:streeteye_test/services/offline/local_db.dart';
import 'package:streeteye_test/services/offline/route_sync_service.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import 'package:streeteye_test/services/radar/audio_radar_service.dart';
import 'package:streeteye_test/services/radar/geofence_engine.dart';
import 'package:streeteye_test/services/radar/location_service.dart';
import 'package:streeteye_test/services/radar/radar_models.dart';
import 'package:streeteye_test/services/sensors/trip_sensor_service.dart';
import 'package:streeteye_test/state/landmark_card_controller.dart';
import 'package:streeteye_test/state/location_permission_controller.dart';
import 'package:streeteye_test/state/navigation_controller.dart';
import '../helpers/temp_database.dart';

const _lng = 106.66;
const _metersPerDegree = 111195.0;

/// A point on a road that runs north, [meters] from its start.
GeoPoint _at(double meters) =>
    GeoPoint(latitude: 10.77 + meters / _metersPerDegree, longitude: _lng);

EnrichedHazard _hazard(String id, double meters, HazardCategory category) => EnrichedHazard(
      id: id,
      category: category,
      severity: 'medium',
      location: _at(meters),
      alertEligible: true,
      status: 'active',
    );

class _Catalog extends MockStreetEyeCatalogAdapter {
  _Catalog() : super(simulatedDelay: Duration.zero);

  @override
  Future<EnrichedSnapshotData> fetchRoutePreviewData(PlannedRouteOption route,
          {bool requestOnlineImages = true}) async =>
      EnrichedSnapshotData(
        hazards: [
          _hazard('pothole', 200, HazardCategory.pothole),
          _hazard('flood', 215, HazardCategory.flood),
        ],
        turnCues: const [],
        cueFallbackReasons: const {},
        warnings: const [],
      );
}

class _Audio extends AudioRadarService {
  final spoken = <String>[];

  @override
  void speakHazard(HazardPoint h) => spoken.add(h.id);

  @override
  void enqueue(String text) {}

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late NavigationController controller;
  late _Audio audio;

  setUp(() async {
    final db = LocalDb(factory: databaseFactoryFfi, path: tempDatabasePath());
    final offlineRoutes =
        RouteSyncService(api: StreetEyeApi(), cache: HazardCacheRepository(db: db));
    final contributions = ContributionRepository(
      api: StreetEyeApi(),
      db: db,
      sessions: const NoSessionProvider(),
      connectivity: const Stream.empty(),
    );
    audio = _Audio();
    controller = NavigationController(
      env: const StreetEyeEnv(useMockData: true, devSimulationEnabled: true),
      routePlanner: OsrmRoutePlannerService(osrmBaseUrl: 'https://osrm.test', useMockOnly: true),
      catalogAdapter: _Catalog(),
      offlineRoutes: offlineRoutes,
      geofenceEngine: GeofenceEngine(),
      locationService: LocationService(openStream: (_) => const Stream.empty()),
      audioService: audio,
      tripSensors: TripSensorService(db: db, openSensor: () => const Stream.empty()),
      contributions: contributions,
      permissionController: LocationPermissionController(),
      landmarkCardController: LandmarkCardController(),
    );
    addTearDown(() async {
      controller.dispose();
      contributions.dispose();
      offlineRoutes.dispose();
      await db.close();
    });
    await controller.selectDestination(StreetEyePilotData.presets.first);
    await controller.startNavigation(allowWithoutGps: true);
  });

  void fix(double meters, {required double kmh, double heading = 0}) {
    final point = _at(meters);
    controller.locationService.onPosition!(Position(
      latitude: point.latitude,
      longitude: point.longitude,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: heading,
      headingAccuracy: 5,
      speed: kmh / 3.6,
      speedAccuracy: 0.5,
    ));
  }

  /// One fix per 8 m, about a second at 30 km/h.
  void ride(double from, double to) {
    for (var m = from; m <= to; m += 8) {
      fix(m, kmh: 30);
    }
  }

  test('asks about the last passed hazard once the bike is under 10 km/h', () {
    ride(110, 190);
    expect(audio.spoken, ['pothole', 'flood']);
    ride(198, 222);
    expect(controller.recentlyPassedHazard, isNull, reason: 'still riding at 30 km/h');

    fix(225, kmh: 12);
    expect(controller.recentlyPassedHazard, isNull);
    fix(227, kmh: 9);
    expect(controller.recentlyPassedHazard?.id, 'flood');
  });

  test('does not ask any more once a vote from here would not count', () {
    ride(110, 260);
    fix(262, kmh: 0);
    expect(controller.recentlyPassedHazard, isNull);
  });

  test('does not ask while waiting right before the hazard', () {
    ride(110, 190);
    // A standing phone has no travel direction: south would put the hazard behind.
    fix(192, kmh: 0, heading: 180);
    fix(192, kmh: 0, heading: 180);
    expect(controller.recentlyPassedHazard, isNull);

    ride(194, 205);
    fix(206, kmh: 5);
    expect(controller.recentlyPassedHazard?.id, 'pothole');
  });

  test('stays silent and asks nothing while hazard alerts are off', () {
    controller.setHazardAlertsEnabled(false);
    ride(110, 222);
    fix(224, kmh: 0);
    expect(audio.spoken, isEmpty);
    expect(controller.recentlyPassedHazard, isNull);
  });

  test('turning hazard alerts off drops the waiting question', () {
    ride(110, 222);
    controller.setHazardAlertsEnabled(false);
    controller.setHazardAlertsEnabled(true);
    fix(224, kmh: 0);
    expect(controller.recentlyPassedHazard, isNull);
  });
}
