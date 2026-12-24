import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streeteye_test/app/app.dart';
import 'package:streeteye_test/app/app_config.dart';
import 'package:streeteye_test/app/app_dependencies.dart';
import 'package:streeteye_test/features/c_navigation/trip_controller.dart';
import 'package:streeteye_test/services/auth/api_session.dart';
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
import '../helpers/route_fixtures.dart';
import '../helpers/temp_database.dart';

class _FakePermissions implements PermissionService {
  AppPermissionStatus whenInUse = AppPermissionStatus.denied;
  AppPermissionStatus grantOnRequest = AppPermissionStatus.granted;
  AppPermissionStatus bg = AppPermissionStatus.denied;
  AppPermissionStatus notif = AppPermissionStatus.denied;

  @override
  Future<AppPermissionStatus> locationWhenInUseStatus() async => whenInUse;
  @override
  Future<AppPermissionStatus> requestLocationWhenInUse() async {
    whenInUse = grantOnRequest;
    return whenInUse;
  }
  @override
  Future<AppPermissionStatus> locationAlwaysStatus() async => bg;
  @override
  Future<AppPermissionStatus> requestLocationAlways() async => bg;
  @override
  Future<AppPermissionStatus> notificationStatus() async => notif;
  @override
  Future<AppPermissionStatus> requestNotification() async => notif;
  @override
  Future<AppPermissionStatus> cameraStatus() async => AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> requestCamera() async => AppPermissionStatus.granted;
  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeSession implements SessionProvider {
  @override
  Future<ApiSession?> current({bool refresh = false}) async =>
      const ApiSession(userId: 'u1', accessToken: 'tok');
}

class _SilentAudio implements TripAudio {
  @override
  bool muted = false;
  @override
  Future<void> init() async {}
  @override
  void enqueue(String text) {}
  @override
  void speakHazard(HazardPoint hazard) {}
  @override
  Future<void> stop() async {}
}

void main() {
  testWidgets('Full M1 happy path: A1 -> A2 -> B2 -> C1 -> C2 -> C19 -> C3 -> E1 -> B2',
      (tester) async {
    final gps = StreamController<Position>.broadcast();
    addTearDown(gps.close);

    final perms = _FakePermissions()..grantOnRequest = AppPermissionStatus.denied;
    final diagnostics = DiagnosticsLog();
    final mapService = SampleMapService();
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      now: () => serverStart,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        diagnostics: diagnostics,
        client: MockClient((req) async {
          final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
          return http.Response.bytes(utf8.encode(jsonEncode(snapshotJson(revision: rev))), 200);
        }),
      ),
    );
    final contributions = ContributionRepository(
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _FakeSession(),
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        diagnostics: diagnostics,
        client: MockClient((req) async {
          final id = (jsonDecode(req.body) as Map)['client_event_id'];
          return http.Response(
            jsonEncode({
              'report_id': 'rep-widget-1',
              'client_event_id': id,
              'accepted': true,
              'eligibility': 'eligible',
              'reason_codes': [],
              'eligible_for_alert': true,
            }),
            201,
          );
        }),
      ),
    );
    final bumps = BumpRecorder(openSensor: () => const Stream.empty(), onBump: contributions.recordBump);
    final location = LocationService(
      openStream: (_) => gps.stream,
      locate: () async => null,
    );
    final audio = _SilentAudio();
    final trip = TripController(
      mapService: mapService,
      routes: routes,
      location: location,
      bumps: bumps,
      audio: audio,
    );
    final deps = AppDependencies(
      config: const AppConfig(apiBaseUrl: 'https://api.test'),
      diagnostics: diagnostics,
      permissions: perms,
      sessionProvider: _FakeSession(),
      adminApi: StreetEyeApi(
        baseUrl: 'https://api.test',
        diagnostics: diagnostics,
        client: MockClient((req) async {
          if (req.url.path == '/api/v1/hazards') {
            return http.Response(jsonEncode({'hazards': []}), 200);
          }
          return http.Response('{}', 404);
        }),
      ),
      mapService: mapService,
      routes: routes,
      contributions: contributions,
      bumps: bumps,
      location: location,
      audio: audio,
      trip: trip,
      prefs: AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
    );
    addTearDown(deps.dispose);

    // Pre-open SQLite-backed bootstrap in runAsync so sqflite_common_ffi runs on the real event loop.
    await tester.runAsync(() => deps.bootstrap());
    await tester.pumpWidget(StreetEyeApp(dependencies: deps, ownsDependencies: false));
    await tester.pumpAndSettle();

    // A1 first-launch welcome screen
    expect(find.text('Bắt đầu'), findsOneWidget);
    await tester.tap(find.text('Bắt đầu'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pumpAndSettle();

    // A2 denied path (K01)
    expect(find.text('Cho phép vị trí khi dùng app'), findsOneWidget);
    await tester.tap(find.text('Cho phép vị trí khi dùng app'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Chưa được cấp quyền vị trí'), findsOneWidget);

    // Grant location -> B2
    perms.grantOnRequest = AppPermissionStatus.granted;
    await tester.tap(find.text('Cho phép vị trí khi dùng app'));
    await tester.pumpAndSettle();
    expect(find.text('Tìm điểm đến…'), findsOneWidget);

    // B2 -> C1 (test empty validation + choose ĐHQG)
    await tester.tap(find.text('Tìm điểm đến…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tìm kiếm'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nhập tên địa điểm'), findsOneWidget);

    await tester.tap(find.text('ĐHQG'));
    await tester.pumpAndSettle();

    // C2 preview shows sample badge
    expect(find.text('ĐHQG TP.HCM (tuyến mẫu)'), findsOneWidget);
    expect(find.text('Tuyến mẫu'), findsOneWidget);

    // C2 -> C19 (decline background still enters C3!)
    await tester.tap(find.text('Bắt đầu đi'));
    await tester.pumpAndSettle();
    expect(find.text('Cảnh báo khi khóa màn hình?'), findsOneWidget);
    await tester.tap(find.text('Chỉ khi mở app'));
    await tester.pumpAndSettle();

    // C3 active navigation
    expect(find.text('Kết thúc'), findsOneWidget);
    expect(find.text('Báo'), findsOneWidget);

    // End trip -> E1 -> back to B2 (pump FakeAsync + wait real SQLite isolate clear and trip save)
    await tester.tap(find.text('Kết thúc'));
    await tester.pump();
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while ((trip.phase != TripPhase.review || contributions.trips.isEmpty) &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(trip.phase, TripPhase.review, reason: 'phase stuck at ${trip.phase}');
    expect(contributions.trips.length, 1, reason: 'completed trip must be persisted for F1');
    await tester.pumpAndSettle();
    expect(find.text('Xem lại chuyến đi'), findsOneWidget);
    await tester.tap(find.text('Xong · về bản đồ'));
    final reviewDeadline = DateTime.now().add(const Duration(seconds: 3));
    while (!contributions.trips.single.reviewed && DateTime.now().isBefore(reviewDeadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(contributions.trips.single.reviewed, isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Tìm điểm đến…'), findsOneWidget);
  });
}
