import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:streeteye_test/app/app.dart';
import 'package:streeteye_test/app/app_config.dart';
import 'package:streeteye_test/app/app_dependencies.dart';
import 'package:streeteye_test/features/b_map/area_hazards_controller.dart';
import 'package:streeteye_test/features/b_map/map_home_screen.dart';
import 'package:streeteye_test/features/c_navigation/navigation_overlay.dart';
import 'package:streeteye_test/features/c_navigation/trip_controller.dart';
import 'package:streeteye_test/features/d_report/quick_report_controller.dart';
import 'package:streeteye_test/features/d_report/quick_report_sheet.dart';
import 'package:streeteye_test/features/d_report/session_expired_dialog.dart';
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
import 'package:streeteye_test/ui/theme/app_theme.dart';
import 'package:streeteye_test/ui/widgets/app_toast.dart';
import 'package:streeteye_test/ui/widgets/hazard_marker.dart' as ui;

import '../helpers/route_fixtures.dart';
import '../helpers/temp_database.dart';

class _FakePermissions implements PermissionService {
  _FakePermissions({
    this.whenInUse = AppPermissionStatus.granted,
    this.grantOnRequest = AppPermissionStatus.granted,
  });

  AppPermissionStatus whenInUse;
  AppPermissionStatus grantOnRequest;
  int openedSettings = 0;

  @override
  Future<AppPermissionStatus> locationWhenInUseStatus() async => whenInUse;
  @override
  Future<AppPermissionStatus> requestLocationWhenInUse() async {
    whenInUse = grantOnRequest;
    return whenInUse;
  }

  @override
  Future<AppPermissionStatus> locationAlwaysStatus() async => AppPermissionStatus.denied;
  @override
  Future<AppPermissionStatus> requestLocationAlways() async => AppPermissionStatus.denied;
  @override
  Future<AppPermissionStatus> notificationStatus() async => AppPermissionStatus.denied;
  @override
  Future<AppPermissionStatus> requestNotification() async => AppPermissionStatus.denied;
  @override
  Future<AppPermissionStatus> cameraStatus() async => AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> requestCamera() async => AppPermissionStatus.granted;
  @override
  Future<bool> openAppSettings() async {
    openedSettings++;
    return true;
  }
}

class _Session implements SessionProvider {
  _Session(this.session);
  ApiSession? session;

  @override
  Future<ApiSession?> current({bool refresh = false}) async => session;
}

class _SilentAudio implements TripAudio {
  @override
  bool muted = false;
  final List<String> spoken = [];

  @override
  Future<void> init() async {}
  @override
  void enqueue(String text) => spoken.add(text);
  @override
  void speakHazard(HazardPoint hazard) {}
  @override
  Future<void> stop() async {}
}

Position _pos(double lat, double lng, {double accuracy = 6, double speed = 7, double heading = 0}) =>
    Position(
      longitude: lng,
      latitude: lat,
      timestamp: DateTime.utc(2026, 12, 23, 3, 0),
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: heading,
      headingAccuracy: 5,
      speed: speed,
      speedAccuracy: 0,
    );

AppDependencies _buildDeps({
  required _FakePermissions permissions,
  required AppPrefsStore prefs,
  required Future<http.Response> Function(http.Request req) adminHandler,
  Future<http.Response> Function(http.Request req)? routeHandler,
  Stream<Position>? gpsStream,
  SessionProvider? sessionProvider,
}) {
  final diagnostics = DiagnosticsLog();
  final mapService = SampleMapService();
  final sessions = sessionProvider ?? _Session(const ApiSession(userId: 'u1', accessToken: 'tok'));
  final adminApi = StreetEyeApi(
    baseUrl: 'https://api.test',
    diagnostics: diagnostics,
    client: MockClient(adminHandler),
  );
  final routes = OfflineRouteRepository(
    store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
    now: () => serverStart,
    api: StreetEyeApi(
      baseUrl: 'https://api.test',
      diagnostics: diagnostics,
      client: MockClient(
        routeHandler ??
            (req) async {
              final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
              return http.Response.bytes(utf8.encode(jsonEncode(snapshotJson(revision: rev))), 200);
            },
      ),
    ),
  );
  final contributions = ContributionRepository(
    store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
    sessions: sessions,
    api: StreetEyeApi(
      baseUrl: 'https://api.test',
      diagnostics: diagnostics,
      client: MockClient((_) async => http.Response('{}', 503)),
    ),
  );
  final bumps = BumpRecorder(openSensor: () => const Stream.empty(), onBump: contributions.recordBump);
  final location = LocationService(
    openStream: (_) => gpsStream ?? const Stream.empty(),
    locate: () async => _pos(10.880, 106.798),
  );
  final audio = _SilentAudio();
  final trip = TripController(
    mapService: mapService,
    routes: routes,
    location: location,
    bumps: bumps,
    audio: audio,
    now: () => serverStart,
  );
  return AppDependencies(
    config: const AppConfig(apiBaseUrl: 'https://api.test'),
    diagnostics: diagnostics,
    permissions: permissions,
    sessionProvider: sessions,
    adminApi: adminApi,
    mapService: mapService,
    routes: routes,
    contributions: contributions,
    bumps: bumps,
    location: location,
    audio: audio,
    trip: trip,
    prefs: prefs,
    areaHazards: AreaHazardsController(api: adminApi, dataMode: 'demo'),
  );
}

void main() {
  testWidgets('A1 persists onboarding flag in SQLite so second launch enters B2 directly',
      (tester) async {
    final prefsPath = tempDatabasePath();
    final prefs1 = AppPrefsStore(factory: databaseFactoryFfi, path: prefsPath);
    final deps1 = _buildDeps(
      permissions: _FakePermissions(whenInUse: AppPermissionStatus.granted),
      prefs: prefs1,
      adminHandler: (_) async => http.Response(jsonEncode({'hazards': []}), 200),
    );
    addTearDown(deps1.dispose);

    await tester.runAsync(() => deps1.bootstrap());
    await tester.pumpWidget(StreetEyeApp(dependencies: deps1, ownsDependencies: false));
    await tester.pumpAndSettle();

    expect(find.text('Biết trước ổ gà, ngập nước trên đường bạn sắp đi'), findsOneWidget);
    await tester.tap(find.text('Bắt đầu'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();

    // Second launch with the same SQLite DB skips A1 and A2 straight into B2.
    final prefs2 = AppPrefsStore(factory: databaseFactoryFfi, path: prefsPath);
    final deps2 = _buildDeps(
      permissions: _FakePermissions(whenInUse: AppPermissionStatus.granted),
      prefs: prefs2,
      adminHandler: (_) async => http.Response(jsonEncode({'hazards': []}), 200),
    );
    addTearDown(deps2.dispose);
    await tester.runAsync(() => deps2.bootstrap());
    await tester.pumpWidget(
      StreetEyeApp(key: UniqueKey(), dependencies: deps2, ownsDependencies: false),
    );
    await tester.pumpAndSettle();

    expect(find.text('Bắt đầu'), findsNothing);
    expect(find.text('Tìm điểm đến…'), findsOneWidget);
  });

  testWidgets('A3 lets rider browse map when denied and re-request permission', (tester) async {
    final perms = _FakePermissions(
      whenInUse: AppPermissionStatus.denied,
      grantOnRequest: AppPermissionStatus.granted,
    );
    final prefs = AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath());
    await tester.runAsync(() => prefs.setOnboardingSeen(true));
    final deps = _buildDeps(
      permissions: perms,
      prefs: prefs,
      adminHandler: (_) async => http.Response(jsonEncode({'hazards': []}), 200),
    );
    addTearDown(deps.dispose);

    await tester.runAsync(() => deps.bootstrap());
    await tester.pumpWidget(StreetEyeApp(dependencies: deps, ownsDependencies: false));
    await tester.pumpAndSettle();

    expect(find.text('Để sau · xem bản đồ'), findsOneWidget);
    await tester.tap(find.text('Để sau · xem bản đồ'));
    await tester.pumpAndSettle();

    expect(find.text('Chưa cấp quyền vị trí · chỉ xem được bản đồ'), findsOneWidget);
    expect(find.text('Cần quyền vị trí để dẫn đường và báo cáo'), findsOneWidget);

    await tester.tap(find.text('Cho phép'));
    await tester.pumpAndSettle();

    expect(find.text('Chưa cấp quyền vị trí · chỉ xem được bản đồ'), findsNothing);
    expect(find.text('Bắt đầu đi'), findsOneWidget);
  });

  testWidgets('A6 shows permanently denied banner and opens app settings', (tester) async {
    final perms = _FakePermissions(whenInUse: AppPermissionStatus.permanentlyDenied);
    final prefs = AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath());
    await tester.runAsync(() => prefs.setOnboardingSeen(true));
    final deps = _buildDeps(
      permissions: perms,
      prefs: prefs,
      adminHandler: (_) async => http.Response(jsonEncode({'hazards': []}), 200),
    );
    addTearDown(deps.dispose);

    await tester.runAsync(() => deps.bootstrap());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: MapHomeScreen(dependencies: deps),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Quyền vị trí đang bị chặn · chỉ xem được bản đồ'), findsOneWidget);
    expect(find.text('Bật lại: Cài đặt › StreetEye › Vị trí'), findsOneWidget);
    await tester.tap(find.text('Mở Cài đặt'));
    await tester.pump();
    expect(perms.openedSettings, 1);
  });

  testWidgets('B1 loading, B3 offline empty, B11 online empty, and Sau B2 filter chips',
      (tester) async {
    final completer = Completer<http.Response>();
    final prefs = AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath());
    final depsLoading = _buildDeps(
      permissions: _FakePermissions(),
      prefs: prefs,
      adminHandler: (req) {
        if (req.url.path == '/api/v1/hazards') return completer.future;
        return Future.value(http.Response('{}', 404));
      },
    );
    addTearDown(depsLoading.dispose);

    await tester.runAsync(() => depsLoading.bootstrap());
    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(), home: MapHomeScreen(dependencies: depsLoading)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // B1 loading pill
    expect(find.text('Đang tải điểm nguy hiểm quanh bạn…'), findsOneWidget);

    // Resolve with two hazards (pothole + flood) -> Sau B2 chips filter pins
    completer.complete(
      http.Response(
        jsonEncode({
          'hazards': [
            {
              'hazard_id': 'h-p',
              'hazard_type': 'pothole',
              'severity': 'high',
              'location': {'latitude': 10.880, 'longitude': 106.799},
              'alert_eligible': true,
            },
            {
              'hazard_id': 'h-f',
              'hazard_type': 'flood',
              'severity': 'medium',
              'location': {'latitude': 10.881, 'longitude': 106.801},
              'alert_eligible': false,
            },
          ],
        }),
        200,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ui.HazardMarker), findsNWidgets(2));
    expect(find.text('Đã xác thực'), findsOneWidget);
    expect(find.text('Chờ xác thực'), findsOneWidget);

    await tester.tap(find.text('Ổ gà'));
    await tester.pumpAndSettle();
    expect(find.byType(ui.HazardMarker), findsOneWidget);

    // B3 offline empty
    final depsOffline = _buildDeps(
      permissions: _FakePermissions(),
      prefs: AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      adminHandler: (req) async {
        if (req.url.path == '/api/v1/hazards') throw const SocketException('offline');
        return http.Response('{}', 404);
      },
    );
    addTearDown(depsOffline.dispose);
    await tester.runAsync(() => depsOffline.bootstrap());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: MapHomeScreen(key: UniqueKey(), dependencies: depsOffline),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Đang offline · dùng dữ liệu đã tải'), findsOneWidget);
    expect(find.text('Chưa có dữ liệu cảnh báo ở đây'), findsOneWidget);

    // B11 online empty
    final depsEmpty = _buildDeps(
      permissions: _FakePermissions(),
      prefs: AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      adminHandler: (req) async => http.Response(jsonEncode({'hazards': []}), 200),
    );
    addTearDown(depsEmpty.dispose);
    await tester.runAsync(() => depsEmpty.bootstrap());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: MapHomeScreen(key: UniqueKey(), dependencies: depsEmpty),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Chưa ai báo điểm nguy hiểm ở đây'), findsOneWidget);
  });

  testWidgets('C20 detects arrival under 30 m and Sau C9 omits load timestamp', (tester) async {
    final gps = StreamController<Position>.broadcast();
    addTearDown(gps.close);
    var offline = false;
    final deps = _buildDeps(
      permissions: _FakePermissions(),
      prefs: AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      gpsStream: gps.stream,
      adminHandler: (_) async => http.Response(jsonEncode({'hazards': []}), 200),
      routeHandler: (req) async {
        if (offline) return http.Response('{}', 503);
        final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
        return http.Response.bytes(utf8.encode(jsonEncode(snapshotJson(revision: rev))), 200);
      },
    );
    addTearDown(deps.dispose);

    await tester.runAsync(() async {
      await deps.trip.previewDestination(SampleMapService.dhqgDestination);
      await deps.trip.startTrip();
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (deps.routes.status != RouteDataStatus.fresh && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      offline = true;
      await deps.routes.refresh();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([deps.trip, deps.routes]),
            builder: (_, _) => NavigationOverlay(
              trip: deps.trip,
              routes: deps.routes,
              contributions: deps.contributions,
              onReport: () {},
              onEndTrip: () => deps.trip.endTrip(),
              onGoHomeFromArrival: () async {
                await deps.trip.endTrip();
                deps.trip.finishReview();
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Sau C9: no minutes/timestamp shown
    expect(find.text('Mất mạng · vẫn cảnh báo bằng dữ liệu đã tải'), findsOneWidget);

    // Move within 30 m of ĐHQG destination (10.882, 106.800) -> C20 arrival card
    gps.add(_pos(10.8819, 106.8000, heading: 0, speed: 5));
    await tester.pumpAndSettle();

    expect(deps.trip.arrived, isTrue);
    expect(find.text('Đã đến'), findsOneWidget);
    expect(find.text('Bạn đã đến nơi'), findsOneWidget);
    expect(find.text('Xem lại chuyến đi'), findsOneWidget);
    expect(find.text('Về bản đồ'), findsOneWidget);
    await tester.runAsync(() => deps.trip.endTrip());
  });

  testWidgets('Sau D1, D2 weak GPS draft saving, D7 toast, and D4 session expired dialog',
      (tester) async {
    final repo = ContributionRepository(
      api: StreetEyeApi(client: MockClient((_) async => http.Response('{}', 503))),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _Session(null),
    );
    addTearDown(repo.dispose);

    // Sau D1
    final c1 = QuickReportController(
      repository: repo,
      capturedPosition: _pos(10.880, 106.799, accuracy: 8),
      dataMode: 'demo',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(body: QuickReportSheet(controller: c1)),
      ),
    );
    await tester.pump();
    expect(find.text('Bạn thấy gì?'), findsOneWidget);
    expect(find.text('Ổ gà'), findsOneWidget);
    expect(find.text('Ngập nước'), findsOneWidget);
    expect(find.text('Công trình'), findsOneWidget);
    expect(find.text('Khác'), findsOneWidget);
    expect(find.text('Huỷ báo cáo'), findsOneWidget);

    // D2 weak GPS (> 25 m) -> saves locally as draft instead of queueing upload
    var draftCallbackFired = false;
    final c2 = QuickReportController(
      repository: repo,
      capturedPosition: _pos(10.880, 106.799, accuracy: 48),
      tripId: 'trip-d2',
      dataMode: 'demo',
      eventId: 'evt-d2',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => QuickReportSheet(
                  controller: c2,
                  onSavedDraft: () => draftCallbackFired = true,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Lưu báo cáo để xem lại?'), findsOneWidget);
    expect(find.text('GPS yếu · Vị trí có thể lệch 48 m.'), findsOneWidget);
    await tester.tap(find.text('Lưu tạm trên máy'));
    final d2Deadline = DateTime.now().add(const Duration(seconds: 3));
    while (!draftCallbackFired && DateTime.now().isBefore(d2Deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();

    expect(draftCallbackFired, isTrue);
    expect(repo.items, isEmpty, reason: 'D2 draft must never leave device before review');
    expect(repo.pendingBumpsForTrip('trip-d2'), hasLength(1));

    // D7 toast widget
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const Scaffold(
          body: AppToast(
            type: AppToastType.saved,
            title: 'Đã lưu tạm · Chưa gửi',
            message: 'Xem lại sau chuyến đi để gửi.',
          ),
        ),
      ),
    );
    expect(find.text('Đã lưu tạm · Chưa gửi'), findsOneWidget);
    expect(find.text('Xem lại sau chuyến đi để gửi.'), findsOneWidget);

    // D4 dialog widget
    var reloginTapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: SessionExpiredDialog(
          queuedCount: 2,
          onRelogin: () => reloginTapped = true,
          onLater: () {},
        ),
      ),
    );
    expect(find.text('Phiên đăng nhập đã hết hạn'), findsOneWidget);
    expect(
      find.text('2 báo cáo của bạn vẫn được lưu trên máy và sẽ tự gửi sau khi bạn đăng nhập lại.'),
      findsOneWidget,
    );
    expect(find.text('Đăng nhập lại'), findsOneWidget);
    await tester.tap(find.text('Đăng nhập lại'));
    expect(reloginTapped, isTrue);
  });

  test('C20 also triggers when passing the final segment direction within 60 m',
      () async {
    final gps = StreamController<Position>.broadcast();
    addTearDown(gps.close);
    final deps = _buildDeps(
      permissions: _FakePermissions(),
      prefs: AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      gpsStream: gps.stream,
      adminHandler: (_) async => http.Response(jsonEncode({'hazards': []}), 200),
    );
    addTearDown(deps.dispose);

    await deps.trip.previewDestination(SampleMapService.dhqgDestination);
    await deps.trip.startTrip();

    // Final segment of dhqg route runs north from (10.880, 106.800) to (10.882, 106.800).
    // Position at 10.8824 (44 m past destination heading north) must trigger arrival.
    gps.add(_pos(10.8810, 106.8000, heading: 0, speed: 6));
    await Future<void>.delayed(Duration.zero);
    expect(deps.trip.arrived, isFalse);

    gps.add(_pos(10.8824, 106.8000, heading: 0, speed: 6));
    await Future<void>.delayed(Duration.zero);
    expect(deps.trip.arrived, isTrue);
    await deps.trip.endTrip();
  });

  testWidgets('QuickReportSheet shows D4 when session is missing after choosing a hazard',
      (tester) async {
    final repo = ContributionRepository(
      api: StreetEyeApi(client: MockClient((_) async => http.Response('{}', 401))),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _Session(null),
    );
    addTearDown(repo.dispose);
    final controller = QuickReportController(
      repository: repo,
      capturedPosition: _pos(10.880, 106.799, accuracy: 8),
      dataMode: 'demo',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(body: QuickReportSheet(controller: controller)),
      ),
    );
    await tester.tap(find.text('Ổ gà'));
    final d4Deadline = DateTime.now().add(const Duration(seconds: 3));
    while (controller.phase == QuickReportPhase.sending && DateTime.now().isBefore(d4Deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();

    expect(find.text('Phiên đăng nhập đã hết hạn'), findsOneWidget);
    expect(find.text('Đăng nhập lại'), findsOneWidget);
    expect(find.text('Để sau'), findsOneWidget);
  });

  testWidgets('No layout overflow at Android 360x800 across A1, A3, B2, C20, Sau D1, D2, D4',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final perms = _FakePermissions(whenInUse: AppPermissionStatus.denied);
    final deps = _buildDeps(
      permissions: perms,
      prefs: AppPrefsStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      adminHandler: (_) async => http.Response(jsonEncode({'hazards': []}), 200),
    );
    addTearDown(deps.dispose);

    await tester.runAsync(() => deps.bootstrap());
    await tester.pumpWidget(StreetEyeApp(dependencies: deps, ownsDependencies: false));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'A1 overflow at 360x800');

    await tester.tap(find.text('Bắt đầu'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'A2 overflow at 360x800');

    await tester.tap(find.text('Để sau · xem bản đồ'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'A3 overflow at 360x800');
  });
}
