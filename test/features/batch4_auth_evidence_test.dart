import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:streeteye_test/features/a_access/email_otp_sheet.dart';
import 'package:streeteye_test/features/b_map/hazard_detail_modal.dart';
import 'package:streeteye_test/features/c_navigation/navigation_overlay.dart';
import 'package:streeteye_test/features/c_navigation/trip_controller.dart';
import 'package:streeteye_test/features/e_review/evidence_photo_screen.dart';
import 'package:streeteye_test/features/e_review/quick_reports_review_screen.dart';
import 'package:streeteye_test/services/auth/api_session.dart';
import 'package:streeteye_test/services/auth/session_store.dart';
import 'package:streeteye_test/services/auth/supabase_session_provider.dart';
import 'package:streeteye_test/services/contributions/contribution.dart';
import 'package:streeteye_test/services/contributions/contribution_repository.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import 'package:streeteye_test/services/maps/sample_map_service.dart';
import 'package:streeteye_test/services/offline/offline_route_repository.dart';
import 'package:streeteye_test/services/offline/route_cache_store.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import 'package:streeteye_test/services/radar/location_service.dart';
import 'package:streeteye_test/services/radar/permissions_service.dart';
import 'package:streeteye_test/services/radar/radar_models.dart';
import 'package:streeteye_test/services/sensors/bump_recorder.dart';
import 'package:streeteye_test/ui/theme/app_theme.dart';
import '../helpers/route_fixtures.dart';
import '../helpers/temp_database.dart';

class _FakePermissions implements PermissionService {
  AppPermissionStatus camera = AppPermissionStatus.granted;
  bool openedSettings = false;

  @override
  Future<AppPermissionStatus> locationWhenInUseStatus() async => AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> requestLocationWhenInUse() async => AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> locationAlwaysStatus() async => AppPermissionStatus.denied;
  @override
  Future<AppPermissionStatus> requestLocationAlways() async => AppPermissionStatus.denied;
  @override
  Future<AppPermissionStatus> notificationStatus() async => AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> requestNotification() async => AppPermissionStatus.granted;
  @override
  Future<AppPermissionStatus> cameraStatus() async => camera;
  @override
  Future<AppPermissionStatus> requestCamera() async => camera;
  @override
  Future<bool> openAppSettings() async {
    openedSettings = true;
    return true;
  }
}

class _FakeSession implements SessionProvider {
  _FakeSession(this.session);
  final ApiSession? session;

  @override
  Future<ApiSession?> current({bool refresh = false}) async => session;
}

class _FakeOtpClient implements EmailOtpClient {
  Future<OtpFlowMode> Function(String email)? onSend;
  Future<ApiSession> Function(String email, String code, OtpFlowMode mode, String? expected)? onVerify;

  @override
  Future<OtpFlowMode> sendEmailOtp(String email) =>
      onSend?.call(email) ?? Future.value(OtpFlowMode.linkGuest);

  @override
  Future<ApiSession> verifyEmailOtp({
    required String rawEmail,
    required String rawCode,
    required OtpFlowMode mode,
    String? expectedOwnerId,
  }) =>
      onVerify?.call(rawEmail, rawCode, mode, expectedOwnerId) ??
      Future.value(ApiSession(userId: 'u1', accessToken: 'tok-2', email: rawEmail));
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

void _setPhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _waitUntil(WidgetTester tester, bool Function() predicate) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!predicate() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  test('SupabaseSessionProvider links email into guest session keeping same userId', () async {
    final path = tempDatabasePath();
    // Pre-seed v1 schema to test v1 -> v2 upgrade too.
    final raw = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        singleInstance: false,
        onCreate: (db, _) => db.execute('''
          CREATE TABLE auth_session(
            slot INTEGER PRIMARY KEY CHECK (slot = 1),
            user_id TEXT NOT NULL,
            access_token TEXT NOT NULL,
            refresh_token TEXT NOT NULL,
            expires_at INTEGER
          )'''),
      ),
    );
    await raw.insert('auth_session', {
      'slot': 1,
      'user_id': 'guest-1',
      'access_token': 'guest-access',
      'refresh_token': 'guest-refresh',
      'expires_at': DateTime.utc(2099, 1, 1).millisecondsSinceEpoch,
    });
    await raw.close();

    final seen = <String>[];
    final provider = SupabaseSessionProvider(
      supabaseUrl: 'https://demo.supabase.co',
      publishableKey: 'pk-test',
      store: SessionStore(factory: databaseFactoryFfi, path: path),
      now: () => DateTime.utc(2026, 12, 23, 15, 0),
      client: MockClient((req) async {
        seen.add('${req.method} ${req.url.path}');
        if (req.method == 'PUT' && req.url.path == '/auth/v1/user') {
          expect(req.headers['authorization'], 'Bearer guest-access');
          return http.Response('{}', 200);
        }
        if (req.method == 'POST' && req.url.path == '/auth/v1/verify') {
          final body = jsonDecode(req.body) as Map;
          expect(body['type'], 'email_change');
          expect(body['email'], 'rider@hcmut.edu.vn');
          expect(body['token'], '123456');
          return http.Response(
            jsonEncode({
              'access_token': 'linked-access',
              'refresh_token': 'linked-refresh',
              'expires_in': 3600,
              'user': {
                'id': 'guest-1',
                'email': 'rider@hcmut.edu.vn',
                'is_anonymous': false,
              },
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(provider.dispose);

    final mode = await provider.sendEmailOtp('rider@hcmut.edu.vn');
    expect(mode, OtpFlowMode.linkGuest);
    final verified = await provider.verifyEmailOtp(
      rawEmail: 'rider@hcmut.edu.vn',
      rawCode: '123456',
      mode: mode,
      expectedOwnerId: 'guest-1',
    );
    expect(verified.userId, 'guest-1');
    expect(verified.email, 'rider@hcmut.edu.vn');
    expect(verified.isAnonymous, isFalse);
    expect(seen, ['PUT /auth/v1/user', 'POST /auth/v1/verify']);
  });

  test('ContributionStore upgrades v3 to v4 with outbox.method and photo_outbox', () async {
    final path = tempDatabasePath();
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 3,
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
          await db.execute('''
            CREATE TABLE trips(
              id TEXT PRIMARY KEY,
              destination_name TEXT NOT NULL,
              route_source TEXT NOT NULL,
              started_at INTEGER NOT NULL,
              ended_at INTEGER NOT NULL,
              distance_m REAL NOT NULL,
              bump_count INTEGER NOT NULL,
              reviewed INTEGER NOT NULL DEFAULT 0
            )''');
        },
      ),
    );
    await db.close();

    final store = ContributionStore(factory: databaseFactoryFfi, path: path);
    addTearDown(store.close);
    await store.addPhoto(
      PhotoOutboxItem(
        id: 'photo-1',
        reportId: 'rep-1',
        localPath: '/tmp/a.jpg',
        mimeType: 'image/jpeg',
        createdAt: DateTime.utc(2026, 12, 23, 15, 0),
      ),
      DateTime.utc(2026, 12, 23, 15, 0),
    );
    await store.enqueue(
      Contribution.typeCorrection(
        id: 'edit-1',
        reportId: 'rep-1',
        hazardType: HazardType.pothole,
        createdAt: DateTime.utc(2026, 12, 23, 15, 0),
      ),
      DateTime.utc(2026, 12, 23, 15, 0),
    );
    expect((await store.photos()).single.id, 'photo-1');
    expect((await store.items()).single.method, 'PATCH');
  });

  testWidgets('A4/A5/A7/A8/A9 email OTP sheet handles errors, resend, and verification at 360x800',
      (tester) async {
    _setPhoneViewport(tester);
    final sendCompleter = Completer<OtpFlowMode>();
    var sendCalls = 0;
    var verifyCalls = 0;
    final client = _FakeOtpClient()
      ..onSend = (_) {
        sendCalls++;
        if (sendCalls == 1) return sendCompleter.future;
        if (sendCalls == 2) return Future.value(OtpFlowMode.linkGuest);
        return Future.error(const OtpFlowException(OtpErrorKind.network));
      }
      ..onVerify = (email, code, mode, _) async {
        verifyCalls++;
        if (verifyCalls == 1) throw const OtpFlowException(OtpErrorKind.invalidCode);
        return ApiSession(userId: 'u1', accessToken: 'tok-ok', email: email);
      };

    ApiSession? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showEmailOtpSheet(
                  context,
                  client: client,
                  queuedCount: 2,
                  resendCooldown: Duration.zero,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // A4
    expect(find.text('Đăng nhập để gửi báo cáo'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'rider@hcmut.edu.vn');
    await tester.tap(find.text('Gửi mã'));
    await tester.pump();

    // A7 sending state
    expect(find.text('Đang gửi mã...'), findsOneWidget);

    // A8 error state
    sendCompleter.completeError(const OtpFlowException(OtpErrorKind.network));
    await tester.pumpAndSettle();
    expect(find.textContaining('Không gửi được mã'), findsOneWidget);
    expect(find.text('Thử lại'), findsOneWidget);

    // Retry succeeds -> A5
    await tester.tap(find.text('Thử lại'));
    await tester.pumpAndSettle();
    expect(find.text('Nhập mã xác nhận'), findsOneWidget);

    // A5 wrong code
    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    await tester.tap(find.text('Xác nhận'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Mã chưa đúng'), findsOneWidget);

    // A9 resend failure
    await tester.tap(find.text('Gửi lại mã'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Không gửi lại được mã'), findsOneWidget);
    expect(find.text('Thử gửi lại mã'), findsOneWidget);

    // Valid retry -> pop with ApiSession
    await tester.tap(find.text('Xác nhận'));
    await tester.pumpAndSettle();
    expect(result?.userId, 'u1');
    expect(result?.email, 'rider@hcmut.edu.vn');
  });

  testWidgets('E3 shows camera permission card; E2 uploads raw bytes and retries failed photo',
      (tester) async {
    _setPhoneViewport(tester);
    final perms = _FakePermissions()..camera = AppPermissionStatus.permanentlyDenied;
    final seenHeaders = <Map<String, String>>[];
    var uploadAttempt = 0;
    final repo = ContributionRepository(
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _FakeSession(const ApiSession(userId: 'u1', accessToken: 'tok')),
      readFileBytes: (_) async => Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          uploadAttempt++;
          seenHeaders.add(Map.of(req.headers));
          if (uploadAttempt == 1) {
            return http.Response(jsonEncode({'error': {'code': 'INVALID_REQUEST'}}), 422);
          }
          return http.Response(
            jsonEncode({
              'report_id': 'rep-e2',
              'photo_no': 1,
              'moderation_status': 'pending',
            }),
            201,
          );
        }),
      ),
    );
    addTearDown(repo.dispose);
    await tester.runAsync(() => repo.start());

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: EvidencePhotoScreen(
          reportId: 'rep-e2',
          hazardType: 'pothole',
          reportedAt: DateTime.utc(2026, 12, 23, 15, 0),
          contributions: repo,
          permissions: perms,
          pickPhoto: (source) async => const PickedEvidencePhoto(
            path: '/fake/pothole.jpg',
            mimeType: 'image/jpeg',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // E3 camera denied state
    expect(find.text('Chưa có quyền dùng camera'), findsOneWidget);
    expect(find.text('Chọn ảnh từ thư viện'), findsOneWidget);

    // Pick from gallery even without camera permission -> first upload fails (422)
    await tester.tap(find.text('Chọn ảnh từ thư viện'));
    await _waitUntil(tester, () => repo.photosForReport('rep-e2').isNotEmpty &&
        repo.photosForReport('rep-e2').single.status == PhotoOutboxStatus.failed);
    await tester.pumpAndSettle();
    expect(find.text('Lỗi · Thử lại'), findsOneWidget);

    // Tap failed tile -> retries using same Idempotency-Key -> succeeds with Chờ duyệt
    final idempotencyKey = repo.photosForReport('rep-e2').single.id;
    await tester.tap(find.text('Lỗi · Thử lại'));
    await _waitUntil(tester, () => repo.photosForReport('rep-e2').single.status == PhotoOutboxStatus.sent);
    await tester.pumpAndSettle();
    expect(find.text('Chờ duyệt'), findsOneWidget);
    expect(seenHeaders.length, 2);
    String? header(Map<String, String> h, String name) {
      for (final e in h.entries) {
        if (e.key.toLowerCase() == name.toLowerCase()) return e.value;
      }
      return null;
    }
    expect(header(seenHeaders.first, 'idempotency-key'), idempotencyKey);
    expect(header(seenHeaders.last, 'idempotency-key'), idempotencyKey);
    expect(header(seenHeaders.last, 'content-type'), 'image/jpeg');
  });

  testWidgets('E4 reclassifies unknown report via PATCH /api/v1/reports/{id} through outbox',
      (tester) async {
    _setPhoneViewport(tester);
    String? patchMethod;
    String? patchPath;
    String? patchBody;
    final unknownReport = Contribution.quickFlag(
      id: '11111111-1111-4111-8111-111111111111',
      dataMode: 'demo',
      latitude: 10.77,
      longitude: 106.66,
      accuracyM: 5,
      headingDeg: 90,
      observedAt: DateTime.utc(2026, 12, 23, 15, 0),
    );
    final repo = ContributionRepository(
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _FakeSession(const ApiSession(userId: 'u1', accessToken: 'tok')),
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          if (req.method == 'PATCH') {
            patchMethod = req.method;
            patchPath = req.url.path;
            patchBody = req.body;
            return http.Response(
              jsonEncode({
                'report_id': 'rep-e4-1',
                'hazard_type': 'pothole',
                'original_hazard_type': 'unknown',
                'corrected_at': '2026-12-23T15:05:00.000Z',
                'editable_until': null,
                'hazard_id': 'haz-1',
                'eligibility': 'eligible',
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'report_id': 'rep-e4-1',
              'client_event_id': unknownReport.id,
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
    addTearDown(repo.dispose);
    await tester.runAsync(() async {
      await repo.start();
      await repo.enqueue(unknownReport);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: QuickReportsReviewScreen(
          contributions: repo,
          now: () => DateTime.utc(2026, 12, 23, 15, 5),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Báo cáo nhanh trong chuyến'), findsOneWidget);
    await tester.tap(find.text('Ổ gà'));
    await _waitUntil(
      tester,
      () =>
          !repo.isSending &&
          repo.latestTypeCorrectionForReport('rep-e4-1')?.status == OutboxStatus.sent,
    );
    await tester.pumpAndSettle();

    expect(patchMethod, 'PATCH');
    expect(patchPath, '/api/v1/reports/rep-e4-1');
    expect(jsonDecode(patchBody!), {'hazard_type': 'pothole'});
    expect(find.text('Đã cập nhật thành Ổ gà'), findsOneWidget);
  });

  testWidgets('C8 hides approved photo when fast and shows below 10 km/h; C18 resolves preview photo',
      (tester) async {
    _setPhoneViewport(tester);
    final futureExp = DateTime.now().toUtc().add(const Duration(minutes: 15)).toIso8601String();
    final expiredExp = DateTime.now().toUtc().subtract(const Duration(minutes: 1)).toIso8601String();
    final hazard = HazardPoint.fromJson({
      'hazard_id': 'haz-photo-1',
      'hazard_type': 'pothole',
      'severity': 'high',
      'location': {'latitude': 10.8700, 'longitude': 106.8035},
      'alert_eligible': true,
      'status': 'active',
      'photos': [
        {
          'report_id': 'rep-p1',
          'photo_no': 1,
          'mime_type': 'image/webp',
          'url': '/api/v1/evidence/rep-p1/1?expires=999&key=abc',
          'url_expires_at': futureExp,
        },
        {
          'report_id': 'rep-p2',
          'photo_no': 1,
          'mime_type': 'image/webp',
          'url': '/api/v1/evidence/rep-p2/1?expires=1&key=old',
          'url_expires_at': expiredExp,
        },
      ],
    });
    expect(
      hazard.livePhotoUrls(apiBaseUrl: 'https://api.test', now: DateTime.now()),
      ['https://api.test/api/v1/evidence/rep-p1/1?expires=999&key=abc'],
    );

    // C18 pre-trip photo strip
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
        home: Scaffold(
          body: HazardDetailModal(
            hazard: hazard,
            contributions: repo,
            dataMode: 'demo',
            apiBaseUrl: 'https://api.test',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Ảnh chứng cứ đã duyệt (1)'), findsOneWidget);

    // C8 speed gate during C3
    final gps = StreamController<Position>.broadcast();
    addTearDown(gps.close);
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      now: () => serverStart,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
          final snap = snapshotJson(revision: rev);
          (snap['hazards'] as List).add({
            'hazard_id': 'haz-photo-1',
            'hazard_type': 'pothole',
            'severity': 'high',
            'location': {'latitude': 10.8700, 'longitude': 106.8035},
            'alert_eligible': true,
            'status': 'active',
            'photos': [
              {
                'report_id': 'rep-p1',
                'photo_no': 1,
                'mime_type': 'image/webp',
                'url': '/api/v1/evidence/rep-p1/1?expires=999&key=abc',
                'url_expires_at': futureExp,
              },
            ],
          });
          return http.Response.bytes(utf8.encode(jsonEncode(snap)), 200);
        }),
      ),
    );
    final trip = TripController(
      mapService: SampleMapService(),
      routes: routes,
      location: LocationService(openStream: (_) => gps.stream, locate: () async => null),
      bumps: BumpRecorder(openSensor: () => const Stream.empty(), onBump: repo.recordBump),
      audio: _SilentAudio(),
    );
    addTearDown(trip.dispose);
    addTearDown(routes.dispose);

    await tester.runAsync(() async {
      await trip.previewDestination(SampleMapService.dhqgDestination);
      await trip.startTrip();
    });
    await _waitUntil(tester, () => routes.hazards.any((h) => h.id == 'haz-photo-1'));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: trip,
            builder: (_, _) => NavigationOverlay(
              trip: trip,
              routes: routes,
              contributions: repo,
              onReport: () {},
              onEndTrip: () {},
              apiBaseUrl: 'https://api.test',
            ),
          ),
        ),
      ),
    );

    // Riding fast (36 km/h = 10 m/s): alert shows, photo is hidden for safety.
    gps.add(Position(
      latitude: 10.8700,
      longitude: 106.8030,
      timestamp: DateTime.utc(2026, 12, 23, 15, 0),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 90,
      headingAccuracy: 5,
      speed: 10,
      speedAccuracy: 1,
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Ổ gà phía trước'), findsOneWidget);
    expect(find.text('Ảnh minh họa'), findsNothing);

    // Slowed down (< 10 km/h = 1.5 m/s): photo appears.
    gps.add(Position(
      latitude: 10.8700,
      longitude: 106.80305,
      timestamp: DateTime.utc(2026, 12, 23, 15, 0, 2),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 90,
      headingAccuracy: 5,
      speed: 1.5,
      speedAccuracy: 1,
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Ảnh minh họa'), findsOneWidget);

    await tester.runAsync(() => trip.endTrip());
  });
}
