import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:streeteye_test/components/report/report_hooks.dart';
import 'package:streeteye_test/config/streeteye_env.dart';
import 'package:streeteye_test/models/p1_route_models.dart';
import 'package:streeteye_test/screens/app_shell_screen.dart';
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
import 'package:streeteye_test/services/trips/trip_history_store.dart';
import 'package:streeteye_test/state/landmark_card_controller.dart';
import 'package:streeteye_test/state/location_permission_controller.dart';
import 'package:streeteye_test/state/navigation_controller.dart';
import 'package:streeteye_test/theme/streeteye_theme.dart';
import '../helpers/temp_database.dart';

class _RecordingAudio extends AudioRadarService {
  final hazards = <String>[];

  @override
  void speakHazard(HazardPoint h) => hazards.add(h.type);

  @override
  void enqueue(String text) {}

  @override
  Future<void> dispose() async {}
}

class _DeniedLocation implements LocationPermissionGateway {
  @override
  Future<PermissionStatus> checkLocationWhenInUse() async => PermissionStatus.denied;
  @override
  Future<PermissionStatus> requestLocationWhenInUse() async => PermissionStatus.denied;
  @override
  Future<PermissionStatus> requestNotificationIfNeeded() async => PermissionStatus.denied;
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<bool> openSystemAppSettings() async => true;
}

/// The hazard server is down.
class _DownCatalog extends MockStreetEyeCatalogAdapter {
  _DownCatalog() : super(simulatedDelay: Duration.zero);

  @override
  Future<EnrichedSnapshotData> fetchRoutePreviewData(PlannedRouteOption route,
          {bool requestOnlineImages = true}) =>
      throw Exception('offline');
}

class _Session implements SessionProvider {
  @override
  Future<ApiSession?> current({bool refresh = false}) async =>
      const ApiSession(userId: 'u1', accessToken: 'tok');
}

Future<void> _waitUntil(WidgetTester tester, bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue, reason: 'condition not reached in time');
}

/// Lets database reads started by the screens finish, or closing the database
/// after the test would wait for them forever.
Future<void> _finishDbWork(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

void main() {
  late LocalDb db;
  late TripHistoryStore history;
  late _RecordingAudio audio;
  late List<http.Request> sent;

  Future<NavigationController> pumpApp(WidgetTester tester, {String dataMode = 'demo'}) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() {
      final loader = FontLoader('BeVietnamPro');
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(rootBundle.load('assets/fonts/BeVietnamPro-$weight.ttf'));
      }
      return loader.load();
    });

    db = LocalDb(factory: databaseFactoryFfi, path: tempDatabasePath());
    await tester.runAsync(() => db.database);
    history = TripHistoryStore(db: db);
    audio = _RecordingAudio();
    sent = [];
    final contributions = ContributionRepository(
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((request) async {
          sent.add(request);
          return http.Response('{}', 500);
        }),
      ),
      db: db,
      sessions: _Session(),
      connectivity: const Stream.empty(),
    );
    final offlineRoutes =
        RouteSyncService(api: StreetEyeApi(), cache: HazardCacheRepository(db: db));
    final permissions = LocationPermissionController(gateway: _DeniedLocation());
    final landmarkCard = LandmarkCardController();
    final controller = NavigationController(
      env: StreetEyeEnv(useMockData: true, devSimulationEnabled: false, dataMode: dataMode),
      routePlanner: OsrmRoutePlannerService(osrmBaseUrl: 'https://osrm.test', useMockOnly: true),
      catalogAdapter: _DownCatalog(),
      offlineRoutes: offlineRoutes,
      geofenceEngine: GeofenceEngine(),
      locationService: LocationService(openStream: (_) => throw StateError('real GPS was opened')),
      audioService: audio,
      tripSensors: TripSensorService(db: db, openSensor: () => const Stream.empty()),
      contributions: contributions,
      permissionController: permissions,
      landmarkCardController: landmarkCard,
      tripHistory: history,
    );
    addTearDown(() async {
      controller.dispose();
      landmarkCard.dispose();
      permissions.dispose();
      contributions.dispose();
      offlineRoutes.dispose();
      await db.close();
    });

    await tester.pumpWidget(MaterialApp(
      theme: StreetEyeTheme.light(),
      home: StreetEyeAppShell(
        controller: controller,
        disableNetworkTiles: true,
        p2Hooks: buildReportHooks(controller, tripHistory: history),
      ),
    ));
    await tester.pump();
    return controller;
  }

  testWidgets('demo trip runs from search to trip review without GPS or network', (tester) async {
    final controller = await pumpApp(tester);

    // The phone itself is in Hà Nội.
    controller.locationService.onPosition!(Position(
      latitude: 21.0285,
      longitude: 105.8542,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    ));

    await tester.tap(find.byTooltip('Tìm điểm đến'));
    await tester.pump();
    await tester.tap(find.text('Demo · 300 Tô Hiến Thành'));
    await tester.pump();
    await tester.pump();
    expect(controller.phase, P1NavigationPhase.routePreview);
    expect(find.text('Demo · 300 Tô Hiến Thành'), findsWidgets);
    expect(controller.activeHazards, hasLength(3));

    await tester.tap(find.text('Bắt đầu'));
    await tester.pump();
    await tester.pump();
    expect(controller.phase, P1NavigationPhase.navigating);
    expect(find.text('Chuyến demo · xe tự chạy'), findsOneWidget);
    expect(controller.nextManeuver!.instructionVi, 'Rẽ trái vào Tô Hiến Thành');

    var wasOffRoute = false;
    for (var second = 0; second < 200; second++) {
      await tester.pump(const Duration(seconds: 1));
      wasOffRoute |= controller.isOffRoute;
      expect(controller.recentlyPassedHazard, isNull, reason: 'the bike never slows down');
    }
    expect(audio.hazards, ['pothole', 'roadwork', 'flood']);
    expect(wasOffRoute, isFalse);
    expect(controller.isGpsWeak, isFalse);
    expect(controller.nextManeuver!.instructionVi, 'Bạn đã đến 300 Tô Hiến Thành');
    expect(controller.distanceToNextManeuverMeters, lessThan(1));
    await _waitUntil(tester, () => controller.contributions.pendingBumps.isNotEmpty);

    await tester.tap(find.text('Thoát'));
    await _waitUntil(tester, () => controller.phase == P1NavigationPhase.explore);
    expect(controller.contributions.items, isEmpty);
    expect(sent, isEmpty);

    // Leaving opens the trips tab, with the sample bump waiting for review.
    await _waitUntil(tester, () => find.text('Demo · 1,3 km · 1 lần xóc').evaluate().isNotEmpty);
    expect(find.text('1 mục chờ xem lại'), findsOneWidget);
    expect(find.text('Tuần này · 0 chuyến · 0,0 km'), findsOneWidget, reason: 'nobody rode those km');

    expect(controller.isDemoTrip, isFalse);
    expect(controller.userLocation.latitude, 21.0285, reason: 'back to the real position');
    expect(controller.currentPosition!.latitude, 21.0285);
    await _finishDbWork(tester);
    final trip = (await tester.runAsync(history.listTrips))!.single;
    expect(trip.distanceM, closeTo(1292, 15));
    expect(trip.bumpCount, 1);
  });

  testWidgets('weak GPS trip lets the rider save a report and review it later', (tester) async {
    const weakBanner = 'Tín hiệu GPS yếu · đang chờ định vị chính xác hơn';
    final controller = await pumpApp(tester);
    await tester.tap(find.byTooltip('Tìm điểm đến'));
    await tester.pump();
    await tester.tap(find.text('Demo · GPS yếu · Tô Hiến Thành'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Bắt đầu'));
    await tester.pump();
    await tester.pump();

    var weakSeconds = 0;
    var wasOffRoute = false;
    final asked = <String>[];
    for (var second = 0; second < 210; second++) {
      await tester.pump(const Duration(seconds: 1));
      wasOffRoute |= controller.isOffRoute;
      final passed = controller.recentlyPassedHazard;
      if (passed != null) {
        asked.add(passed.type);
        expect(controller.currentPosition!.speed, 0, reason: 'asks at the red light');
        // A vote on a sample hazard stays in the app.
        await tester.tap(find.text('Vẫn còn'));
        await tester.pump();
        expect(find.text('Đây là điểm mẫu của chuyến demo'), findsOneWidget);
      }
      if (!controller.isGpsWeak) continue;
      weakSeconds++;
      if (weakSeconds == 5) {
        expect(find.text(weakBanner), findsOneWidget);
        await tester.tap(find.text('Báo'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Lưu tạm trên máy'));
        await _waitUntil(
            tester, () => controller.contributions.pendingBumps.any((b) => b.isManualDraft));
      }
    }
    expect(asked, ['roadwork']);
    expect(weakSeconds, closeTo(25, 2));
    expect(controller.isGpsWeak, isFalse);
    expect(wasOffRoute, isFalse);
    expect(audio.hazards, ['pothole', 'roadwork', 'flood']);
    final draft = controller.contributions.pendingBumps.singleWhere((b) => b.isManualDraft);
    expect(draft.accuracyM, 40);
    expect(sent, isEmpty);

    await tester.tap(find.text('Thoát'));
    await _waitUntil(tester, () => controller.phase == P1NavigationPhase.explore);
    await _waitUntil(tester, () => find.text('2 mục chờ xem lại').evaluate().isNotEmpty);
    await _finishDbWork(tester);
    final trip = (await tester.runAsync(history.listTrips))!.single;
    expect(trip.distanceM, closeTo(1292, 15), reason: 'the weak stretch still counts');
  });

  testWidgets('normal search leaves the demo trip', (tester) async {
    final controller = await pumpApp(tester);
    final before = controller.userLocation;

    await tester.tap(find.byTooltip('Tìm điểm đến'));
    await tester.pump();
    await tester.tap(find.text('Demo · 300 Tô Hiến Thành'));
    await tester.pump();
    controller.backToExplore();
    await tester.pump();
    expect(controller.isDemoTrip, isFalse);
    expect(controller.userLocation, before);

    await controller.selectDestination(StreetEyePilotData.presets.first);
    expect(controller.activeHazards, isEmpty, reason: 'sample hazards belong to the demo only');
    await _finishDbWork(tester);
  });

  testWidgets('demo trips fit a small screen with large text and the keyboard open',
      (tester) async {
    await pumpApp(tester);
    tester.view.physicalSize = const Size(360, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.tap(find.byTooltip('Tìm điểm đến'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    final firstPlace = find.text(StreetEyePilotData.presets.first.name);
    await tester.scrollUntilVisible(firstPlace, 80,
        scrollable: find
            .ancestor(
                of: find.text('Demo · 300 Tô Hiến Thành'), matching: find.byType(Scrollable))
            .first);
    await tester.pump();
    expect(firstPlace.hitTestable(), findsOneWidget);
    await _finishDbWork(tester);
  });

  testWidgets('demo trip is hidden when the app uses live data', (tester) async {
    await pumpApp(tester, dataMode: 'live');
    await tester.tap(find.byTooltip('Tìm điểm đến'));
    await tester.pump();
    expect(find.textContaining('Demo · '), findsNothing);
    await _finishDbWork(tester);
  });
}
