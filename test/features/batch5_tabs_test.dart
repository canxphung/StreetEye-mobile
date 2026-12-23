import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:streeteye_test/app/app_config.dart';
import 'package:streeteye_test/app/app_dependencies.dart';
import 'package:streeteye_test/features/c_navigation/trip_controller.dart';
import 'package:streeteye_test/features/f_tabs/contributions_tab_screen.dart';
import 'package:streeteye_test/features/f_tabs/main_shell_screen.dart';
import 'package:streeteye_test/features/f_tabs/me_tab_screen.dart';
import 'package:streeteye_test/features/f_tabs/trips_tab_screen.dart';
import 'package:streeteye_test/services/auth/api_session.dart';
import 'package:streeteye_test/services/contributions/contribution.dart';
import 'package:streeteye_test/services/contributions/contribution_repository.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import 'package:streeteye_test/services/maps/sample_map_service.dart';
import 'package:streeteye_test/services/offline/offline_route_repository.dart';
import 'package:streeteye_test/services/offline/route_cache_store.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import 'package:streeteye_test/services/prefs/app_prefs_store.dart';
import 'package:streeteye_test/services/radar/location_service.dart';
import 'package:streeteye_test/services/radar/permissions_service.dart';
import 'package:streeteye_test/services/radar/radar_models.dart';
import 'package:streeteye_test/services/sensors/bump_recorder.dart';
import 'package:streeteye_test/services/telemetry/diagnostics_log.dart';
import 'package:streeteye_test/ui/theme/app_theme.dart';
import 'package:streeteye_test/ui/widgets/app_bottom_nav.dart';
import '../helpers/route_fixtures.dart';
import '../helpers/temp_database.dart';

class _FakePermissions implements PermissionService {
  AppPermissionStatus whenInUse = AppPermissionStatus.granted;
  AppPermissionStatus always = AppPermissionStatus.denied;
  AppPermissionStatus notif = AppPermissionStatus.granted;

  @override
  Future<AppPermissionStatus> locationWhenInUseStatus() async => whenInUse;
  @override
  Future<AppPermissionStatus> requestLocationWhenInUse() async => whenInUse = AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> locationAlwaysStatus() async => always;
  @override
  Future<AppPermissionStatus> requestLocationAlways() async => always = AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> notificationStatus() async => notif;
  @override
  Future<AppPermissionStatus> requestNotification() async => notif = AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> cameraStatus() async => AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> requestCamera() async => AppPermissionStatus.granted;
  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeSession implements SessionProvider {
  _FakeSession(this.session);
  ApiSession? session;

  @override
  Future<ApiSession?> current({bool refresh = false}) async => session;
}

class _RecordingAudio implements TripAudio {
  @override
  bool muted = false;
  final List<String> spoken = [];
  final List<HazardPoint> hazards = [];

  @override
  Future<void> init() async {}
  @override
  void enqueue(String text) {
    if (!muted) spoken.add(text);
  }

  @override
  void speakHazard(HazardPoint hazard) {
    if (!muted) hazards.add(hazard);
  }

  @override
  Future<void> stop() async {}
}

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void _setPhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Position _fix(double lat, double lng, {double speed = 8.0, double heading = 90.0}) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.utc(2026, 12, 23, 3, 0),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: heading,
      headingAccuracy: 5,
      speed: speed,
      speedAccuracy: 1,
    );

AppDependencies _buildDeps({
  required SessionProvider session,
  required http.Client adminClient,
  http.Client? contribClient,
  http.Client? routeClient,
  StreamController<Position>? gps,
  _RecordingAudio? audio,
  String? prefsPath,
  String? contribPath,
}) {
  final diagnostics = DiagnosticsLog();
  final mapService = SampleMapService();
  final routes = OfflineRouteRepository(
    store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
    now: () => serverStart,
    api: StreetEyeApi(
      baseUrl: 'https://api.test',
      diagnostics: diagnostics,
      client: routeClient ??
          MockClient((req) async {
            final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
            return http.Response.bytes(utf8.encode(jsonEncode(snapshotJson(revision: rev))), 200);
          }),
    ),
  );
  final contributions = ContributionRepository(
    store: ContributionStore(factory: databaseFactoryFfi, path: contribPath ?? tempDatabasePath()),
    sessions: session,
    api: StreetEyeApi(
      baseUrl: 'https://api.test',
      diagnostics: diagnostics,
      client: contribClient ??
          MockClient((req) async {
            final id = (jsonDecode(req.body) as Map)['client_event_id'];
            return http.Response(
              jsonEncode({
                'report_id': 'rep-1',
                'client_event_id': id,
                'accepted': true,
                'eligibility': 'eligible',
                'reason_codes': [],
                'eligible_for_alert': false,
              }),
              201,
            );
          }),
    ),
  );
  final bumps = BumpRecorder(openSensor: () => const Stream.empty(), onBump: contributions.recordBump);
  final location = LocationService(
    openStream: (_) => (gps?.stream ?? const Stream.empty()),
    locate: () async => null,
  );
  final usedAudio = audio ?? _RecordingAudio();
  final trip = TripController(
    mapService: mapService,
    routes: routes,
    location: location,
    bumps: bumps,
    audio: usedAudio,
  );
  return AppDependencies(
    config: const AppConfig(apiBaseUrl: 'https://api.test'),
    diagnostics: diagnostics,
    permissions: _FakePermissions(),
    sessionProvider: session,
    adminApi: StreetEyeApi(baseUrl: 'https://api.test', diagnostics: diagnostics, client: adminClient),
    mapService: mapService,
    routes: routes,
    contributions: contributions,
    bumps: bumps,
    location: location,
    audio: usedAudio,
    trip: trip,
    prefs: AppPrefsStore(factory: databaseFactoryFfi, path: prefsPath ?? tempDatabasePath()),
    areaHazards: null,
  );
}

void main() {
  test('ContributionStore upgrades v2 database to v3 and persists trips', () async {
    final path = tempDatabasePath();
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 2,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE bump_candidates(
              id TEXT PRIMARY KEY,
              observed_at INTEGER NOT NULL,
              latitude REAL NOT NULL,
              longitude REAL NOT NULL,
              accuracy_m REAL,
              heading_deg REAL,
              speed_kmh REAL,
              peak_accel_g REAL NOT NULL,
              trip_id TEXT
            )''');
          await db.execute('''
            CREATE TABLE outbox(
              id TEXT PRIMARY KEY,
              path TEXT NOT NULL,
              payload TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              status TEXT NOT NULL,
              owner TEXT,
              attempts INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              result TEXT
            )''');
        },
      ),
    );
    await db.close();

    final store = ContributionStore(factory: databaseFactoryFfi, path: path);
    addTearDown(store.close);
    expect(await store.trips(), isEmpty);

    final t1 = TripRecord(
      id: 'trip-1',
      destinationName: 'ĐHQG TP.HCM',
      routeSource: 'sample',
      startedAt: DateTime.utc(2026, 12, 23, 2, 0),
      endedAt: DateTime.utc(2026, 12, 23, 2, 15),
      distanceMeters: 5100,
      bumpCount: 2,
    );
    final t2 = TripRecord(
      id: 'trip-2',
      destinationName: 'Quận 10',
      routeSource: 'sample',
      startedAt: DateTime.utc(2026, 12, 23, 3, 0),
      endedAt: DateTime.utc(2026, 12, 23, 3, 20),
      distanceMeters: 3200,
      bumpCount: 0,
      reviewed: true,
    );
    await store.saveTrip(t1);
    await store.saveTrip(t2);

    final loaded = await store.trips();
    expect(loaded.map((t) => t.id).toList(), ['trip-2', 'trip-1']);
    await store.markTripReviewed('trip-1');
    final afterReview = await store.trips();
    expect(afterReview.firstWhere((t) => t.id == 'trip-1').reviewed, isTrue);

    // Pruning old outbox/bumps must keep local trip history.
    await store.prune(DateTime.utc(2027, 1, 1));
    expect((await store.trips()).length, 2);
  });

  testWidgets('Shell switches tabs without reloading map and hides bottom nav during C3',
      (tester) async {
    _setPhoneViewport(tester);
    var hazardsCalls = 0;
    final deps = _buildDeps(
      session: _FakeSession(const ApiSession(userId: 'u1', accessToken: 'tok')),
      adminClient: MockClient((req) async {
        if (req.url.path == '/api/v1/hazards') {
          hazardsCalls++;
          return http.Response(jsonEncode({'hazards': []}), 200);
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(deps.dispose);

    await tester.runAsync(() => deps.bootstrap());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: MainShellScreen(dependencies: deps),
      ),
    );
    await tester.pumpAndSettle();
    expect(hazardsCalls, 1);

    // Switch through every tab and back to Map at 360x800 with zero overflow.
    await tester.tap(find.text('Chuyến đi'));
    await tester.pumpAndSettle();
    expect(find.text('Chưa có chuyến đi nào'), findsOneWidget);

    await tester.tap(find.text('Đóng góp'));
    await tester.pumpAndSettle();
    expect(find.text('Đóng góp của tôi'), findsOneWidget);

    await tester.tap(find.text('Tôi'));
    await tester.pumpAndSettle();
    expect(find.text('Cảnh báo bằng giọng nói'), findsOneWidget);

    await tester.tap(find.text('Bản đồ'));
    await tester.pumpAndSettle();
    expect(hazardsCalls, 1, reason: 'Switching tabs must keep map alive without reloading hazards');

    // Bottom tab bar hides during active C3 navigation.
    await tester.runAsync(() => deps.trip.previewDestination(SampleMapService.dhqgDestination));
    await tester.pumpAndSettle();
    expect(find.byType(AppBottomNav), findsNothing);

    await tester.runAsync(() => deps.trip.startTrip());
    await tester.pumpAndSettle();
    expect(find.byType(AppBottomNav), findsNothing);

    await tester.runAsync(() => deps.trip.endTrip());
    await tester.pumpAndSettle();
  });

  testWidgets('F2 shows empty state on fresh DB; F1 displays two completed trips', (tester) async {
    _setPhoneViewport(tester);
    var startedFirst = false;
    final store = ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath());
    final repo = ContributionRepository(
      store: store,
      sessions: _FakeSession(null),
      api: StreetEyeApi(baseUrl: 'https://api.test', client: MockClient((_) async => http.Response('{}', 200))),
    );
    addTearDown(repo.dispose);
    await tester.runAsync(() => repo.start());

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: TripsTabScreen(
          contributions: repo,
          onStartFirstTrip: () => startedFirst = true,
          now: () => DateTime.utc(2026, 12, 23, 5, 0),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // F2 empty state
    expect(find.text('Chưa có chuyến đi nào'), findsOneWidget);
    await tester.tap(find.text('Bắt đầu chuyến đầu tiên'));
    expect(startedFirst, isTrue);

    // Save two trips -> F1 displays 2 rows
    unawaited(repo.saveTrip(TripRecord(
      id: 'trip-a',
      destinationName: 'ĐHQG',
      routeSource: 'sample',
      startedAt: DateTime.utc(2026, 12, 23, 2, 50),
      endedAt: DateTime.utc(2026, 12, 23, 3, 5),
      distanceMeters: 5100,
      bumpCount: 1,
    )));
    unawaited(repo.recordBump(BumpCandidate(
      id: 'bump-a1',
      observedAt: DateTime.utc(2026, 12, 23, 2, 55),
      latitude: 10.77,
      longitude: 106.66,
      accuracyM: 5,
      headingDeg: 90,
      speedKmh: 25,
      peakG: 2.3,
      tripId: 'trip-a',
    )));
    unawaited(repo.saveTrip(TripRecord(
      id: 'trip-b',
      destinationName: 'Quận 10',
      routeSource: 'sample',
      startedAt: DateTime.utc(2026, 12, 22, 10, 40),
      endedAt: DateTime.utc(2026, 12, 22, 11, 5),
      distanceMeters: 7100,
      bumpCount: 0,
      reviewed: true,
    )));
    await _waitUntil(tester, () => repo.trips.length == 2 && repo.pendingBumps.length == 1);
    await tester.pumpAndSettle();

    expect(find.text('1 lần xóc chờ xem lại'), findsOneWidget);
    expect(find.text('Đã xem lại'), findsOneWidget);
    expect(find.textContaining('5,1 km'), findsOneWidget);
    expect(find.textContaining('7,1 km'), findsOneWidget);
    expect(find.textContaining('Tuần này · 2 chuyến'), findsOneWidget);
  });

  testWidgets('F5 prompts sign-in when unauthenticated', (tester) async {
    _setPhoneViewport(tester);
    final repo = ContributionRepository(
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _FakeSession(null),
      api: StreetEyeApi(baseUrl: 'https://api.test', client: MockClient((_) async => http.Response('{}', 200))),
    );
    addTearDown(repo.dispose);
    await tester.runAsync(() => repo.start());

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: ContributionsTabScreen(
          contributions: repo,
          sessions: _FakeSession(null),
          api: StreetEyeApi(baseUrl: 'https://api.test', client: MockClient((_) async => http.Response('{}', 200))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Đăng nhập để xem đóng góp'), findsOneWidget);
    expect(find.text('Đăng nhập'), findsOneWidget);
  });

  testWidgets('F3 groups local outbox statuses and refreshes via GET /api/v1/reports/{id}',
      (tester) async {
    _setPhoneViewport(tester);
    final requestedPaths = <String>[];
    final sentItem = Contribution.quickFlag(
      id: '11111111-1111-4111-8111-111111111111',
      dataMode: 'demo',
      latitude: 10.77,
      longitude: 106.66,
      accuracyM: 5,
      headingDeg: 90,
      observedAt: DateTime.utc(2026, 12, 23, 3, 0),
      hazardType: HazardType.pothole,
    );
    final rejectedItem = Contribution.quickFlag(
      id: '22222222-2222-4222-8222-222222222222',
      dataMode: 'demo',
      latitude: 10.77,
      longitude: 106.66,
      accuracyM: 5,
      headingDeg: 90,
      observedAt: DateTime.utc(2026, 12, 23, 3, 1),
      hazardType: HazardType.flood,
    );
    final session = _FakeSession(const ApiSession(userId: 'u1', accessToken: 'tok'));
    final repo = ContributionRepository(
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: session,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          final body = jsonDecode(req.body) as Map;
          if (body['client_event_id'] == sentItem.id) {
            return http.Response(
              jsonEncode({
                'report_id': 'rep-f3-1',
                'client_event_id': sentItem.id,
                'accepted': true,
                'eligibility': 'eligible',
                'reason_codes': [],
                'eligible_for_alert': false,
              }),
              201,
            );
          }
          return http.Response(
            jsonEncode({'error': {'code': 'OUTSIDE_PILOT'}}),
            422,
          );
        }),
      ),
    );
    addTearDown(repo.dispose);
    final adminApi = StreetEyeApi(
      baseUrl: 'https://api.test',
      client: MockClient((req) async {
        requestedPaths.add(req.url.path);
        return http.Response(
          jsonEncode({
            'receipt': {
              'report_id': 'rep-f3-1',
              'eligibility': 'eligible',
              'eligible_for_alert': true,
            },
            'hazard': {'status': 'open'},
          }),
          200,
        );
      }),
    );
    addTearDown(adminApi.close);

    await tester.runAsync(() async {
      await repo.start();
      await repo.enqueue(sentItem);
      await repo.enqueue(rejectedItem);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: ContributionsTabScreen(
          contributions: repo,
          sessions: session,
          api: adminApi,
          now: () => DateTime.utc(2026, 12, 23, 4, 0),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Chờ người khác xác nhận'), findsOneWidget);
    expect(find.text('Bị từ chối'), findsOneWidget);
    expect(find.text('Lỗi (1)'), findsOneWidget);

    // Refresh updates status using GET /api/v1/reports/{id}.
    await tester.tap(find.bySemanticsLabel('Cập nhật trạng thái đóng góp'));
    await _waitUntil(tester, () => requestedPaths.contains('/api/v1/reports/rep-f3-1'));
    await tester.pumpAndSettle();
    expect(find.text('Đang cảnh báo'), findsOneWidget);

    // Filter to failed items.
    await tester.tap(find.text('Lỗi (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Bị từ chối'), findsOneWidget);
    expect(find.text('Đang cảnh báo'), findsNothing);
  });

  testWidgets('F4 turning off voice persists in prefs and mutes C3 audio alerts', (tester) async {
    _setPhoneViewport(tester);
    final gps = StreamController<Position>.broadcast();
    addTearDown(gps.close);
    final audio = _RecordingAudio();
    final prefsPath = tempDatabasePath();
    final deps = _buildDeps(
      session: _FakeSession(const ApiSession(userId: 'u1', accessToken: 'tok')),
      adminClient: MockClient((_) async => http.Response('{}', 404)),
      gps: gps,
      audio: audio,
      prefsPath: prefsPath,
    );
    addTearDown(deps.dispose);

    await tester.runAsync(() => deps.bootstrap());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: MeTabScreen(dependencies: deps),
      ),
    );
    await tester.pumpAndSettle();

    expect(deps.trip.audioMuted, isFalse);
    await tester.tap(find.text('Cảnh báo bằng giọng nói'));
    await _waitUntil(tester, () => !deps.prefs.voiceEnabled);
    await tester.pumpAndSettle();

    expect(deps.trip.audioMuted, isTrue);
    expect(audio.muted, isTrue);

    // Confirm a hazard approached in C3 is NOT spoken while muted.
    await tester.runAsync(() => deps.trip.previewDestination(SampleMapService.dhqgDestination));
    await tester.runAsync(() => deps.trip.startTrip());
    gps.add(_fix(10.8700, 106.8030, speed: 8, heading: 90));
    await tester.pump(const Duration(milliseconds: 50));
    expect(audio.spoken, isEmpty);
    expect(audio.hazards, isEmpty);

    await tester.runAsync(() => deps.trip.endTrip());

    // Persistence survives reopening AppPrefsStore.
    final reopened = AppPrefsStore(factory: databaseFactoryFfi, path: prefsPath);
    addTearDown(reopened.close);
    await tester.runAsync(() => reopened.load());
    expect(reopened.voiceEnabled, isFalse);
  });
}
