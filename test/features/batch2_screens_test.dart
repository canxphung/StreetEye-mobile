import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:streeteye_test/features/b_map/hazard_detail_modal.dart';
import 'package:streeteye_test/features/c_navigation/post_pass_verification_card.dart';
import 'package:streeteye_test/features/c_navigation/trip_controller.dart';
import 'package:streeteye_test/services/auth/api_session.dart';
import 'package:streeteye_test/services/contributions/contribution.dart';
import 'package:streeteye_test/services/contributions/contribution_repository.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import 'package:streeteye_test/services/maps/sample_map_service.dart';
import 'package:streeteye_test/services/offline/offline_route_repository.dart';
import 'package:streeteye_test/services/offline/route_cache_store.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import 'package:streeteye_test/services/radar/location_service.dart';
import 'package:streeteye_test/services/radar/radar_models.dart';
import 'package:streeteye_test/services/sensors/bump_recorder.dart';
import 'package:streeteye_test/ui/theme/app_theme.dart';

import '../helpers/route_fixtures.dart';
import '../helpers/temp_database.dart';

class _Session implements SessionProvider {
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

Position _fix(double lat, double lng, {double speed = 8.33, double heading = 90}) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: serverStart,
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: heading,
      headingAccuracy: 5,
      speed: speed,
      speedAccuracy: 0,
    );

void main() {
  group('B4–B7, B12, B13 type × status detail variants', () {
    final cases = <(String, String, String, String)>[
      ('pothole', 'active', 'Ổ gà lớn giữa làn', 'Đang cảnh báo'),
      ('pothole', 'pending', 'Ổ gà vừa được báo', 'Chờ xác thực'),
      ('roadwork', 'active', 'Công trình trên đường', 'Đang cảnh báo'),
      ('roadwork', 'pending', 'Rào chắn thi công', 'Chờ xác thực'),
      ('flood', 'active', 'Đoạn đường ngập', 'Đang cảnh báo'),
      ('flood', 'pending', 'Đoạn ngập vừa được báo', 'Chờ xác thực'),
      ('unknown', 'active', 'Sự cố trên đường', 'Đang cảnh báo'),
      ('unknown', 'pending', 'Sự cố chưa rõ loại', 'Chờ xác thực'),
    ];

    for (final (type, status, expectedTitle, expectedBadge) in cases) {
      testWidgets('$type × $status renders expected title and badge at 360x800', (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = ContributionRepository(
          api: StreetEyeApi(client: MockClient((_) async => http.Response('{}', 503))),
          store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
          sessions: _Session(),
        );
        addTearDown(repo.dispose);

        final hazard = HazardPoint(
          id: 'h-$type-$status',
          type: type,
          severity: 'high',
          lat: 10.770,
          lng: 106.660,
          alertEligible: status == 'active',
          status: status,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: HazardDetailModal(
                  hazard: hazard,
                  contributions: repo,
                  dataMode: 'demo',
                  distanceMeters: 120,
                  now: () => serverStart,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text(expectedTitle), findsOneWidget);
        expect(find.text(expectedBadge), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('B9 offline vote queues locally then sends once when online (B8 + B16)',
      (tester) async {
    var offline = true;
    final receivedIds = <String>[];
    final repo = ContributionRepository(
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          if (offline) throw const SocketException('offline');
          final body = jsonDecode(req.body) as Map;
          receivedIds.add(body['client_event_id'] as String);
          return http.Response(
            jsonEncode({
              'verification_id': 'v-1',
              'client_event_id': body['client_event_id'],
              'accepted': true,
            }),
            201,
          );
        }),
      ),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _Session(),
      retryDelays: const [Duration(hours: 1)],
      now: () => serverStart,
    );
    addTearDown(repo.dispose);

    final hazard = HazardPoint(
      id: 'h-offline-vote',
      type: 'pothole',
      severity: 'high',
      lat: 10.770,
      lng: 106.660,
      alertEligible: true,
      status: 'active',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: HazardDetailModal(
              hazard: hazard,
              contributions: repo,
              dataMode: 'demo',
              now: () => serverStart,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Vẫn còn'));
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (find.text('Bạn đã bỏ phiếu · chờ gửi khi có mạng').evaluate().isEmpty &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }

    // B9: saved locally, waiting for network
    expect(repo.items, hasLength(1), reason: 'items=${repo.items.length}, isSending=${repo.isSending}, err=${repo.lastError}');
    expect(repo.items.single.status, OutboxStatus.queued, reason: 'status=${repo.items.single.status}');
    expect(find.text('Bạn đã bỏ phiếu · chờ gửi khi có mạng'), findsOneWidget);
    expect(receivedIds, isEmpty);

    // Turn network back on and flush -> exactly ONE vote sent, UI updates to B8!
    offline = false;
    unawaited(repo.flush());
    final b8Deadline = DateTime.now().add(const Duration(seconds: 3));
    while (find.text('Bạn đã bỏ phiếu cho điểm này hôm nay').evaluate().isEmpty &&
        DateTime.now().isBefore(b8Deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(receivedIds, hasLength(1));
    expect(find.text('Bạn đã bỏ phiếu cho điểm này hôm nay'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('B10 rejected vote keeps vote buttons available for retry', (tester) async {
    final repo = ContributionRepository(
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({'error': {'code': 'OUTSIDE_PILOT', 'message': 'Outside'}}),
            422,
          ),
        ),
      ),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _Session(),
      now: () => serverStart,
    );
    addTearDown(repo.dispose);

    final hazard = HazardPoint(
      id: 'h-fail-vote',
      type: 'flood',
      severity: 'medium',
      lat: 10.770,
      lng: 106.660,
      alertEligible: true,
      status: 'active',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: HazardDetailModal(
              hazard: hazard,
              contributions: repo,
              dataMode: 'demo',
              now: () => serverStart,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Đã hết'));
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (find.text('Chưa gửi được phiếu').evaluate().isEmpty &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(repo.items, hasLength(1), reason: 'items=${repo.items.length}, isSending=${repo.isSending}, err=${repo.lastError}');
    expect(repo.items.single.status, OutboxStatus.rejected, reason: 'status=${repo.items.single.status}, result=${repo.items.single.result}');
    expect(find.text('Chưa gửi được phiếu'), findsOneWidget);
    expect(find.text('Vẫn còn'), findsOneWidget);
    expect(find.text('Đã hết'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  test('C4 does not show at 30 km/h, appears when stopped (< 10 km/h), and hides if speeding up',
      () async {
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      now: () => serverStart,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
          return http.Response.bytes(
            utf8.encode(jsonEncode(snapshotJson(revision: rev, generatedAt: serverStart))),
            200,
          );
        }),
      ),
    );
    final gps = StreamController<Position>.broadcast();
    addTearDown(gps.close);
    final bumps = BumpRecorder(openSensor: () => const Stream.empty(), onBump: (_) async {});
    final trip = TripController(
      mapService: SampleMapService(),
      routes: routes,
      location: LocationService(openStream: (_) => gps.stream),
      bumps: bumps,
      audio: _SilentAudio(),
      now: () => serverStart,
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
      bumps.dispose();
    });

    await trip.previewDestination(SampleMapService.dhqgDestination);
    await trip.startTrip();
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (routes.status != RouteDataStatus.fresh && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    // Approach and pass h1 (at 10.880, 106.799) at 30 km/h (8.33 m/s): C4 must stay hidden!
    gps.add(_fix(10.880, 106.7985, speed: 8.33));
    await Future<void>.delayed(Duration.zero);
    expect(trip.activeHazardAlert?.id, 'h1');
    gps.add(_fix(10.880, 106.7992, speed: 8.33));
    await Future<void>.delayed(Duration.zero);
    expect(trip.activeHazardAlert, isNull);
    expect(trip.activePostPassPrompt, isNull);

    // Pause (speed 0): C4 now appears!
    gps.add(_fix(10.880, 106.7992, speed: 0));
    await Future<void>.delayed(Duration.zero);
    expect(trip.activePostPassPrompt?.id, 'h1');

    // Speed back up (>= 10 km/h): C4 disappears safely!
    gps.add(_fix(10.880, 106.7993, speed: 4.0));
    await Future<void>.delayed(Duration.zero);
    expect(trip.activePostPassPrompt, isNull);
  });

  testWidgets('C4 PostPassVerificationCard auto-dismisses after 5 s with no vote', (tester) async {
    var dismissed = false;
    VerificationResult? voted;
    final hazard = HazardPoint(
      id: 'h-c4',
      type: 'flood',
      severity: 'high',
      lat: 10.770,
      lng: 106.660,
      alertEligible: true,
      status: 'active',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: PostPassVerificationCard(
              hazard: hazard,
              onVote: (r) => voted = r,
              onDismiss: () => dismissed = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Đoạn vừa qua còn ngập?'), findsOneWidget);
    expect(find.text('Tự đóng sau 5 giây, không gửi phiếu'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 200));
    expect(dismissed, isTrue);
    expect(voted, isNull);
  });
}
