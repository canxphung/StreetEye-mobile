import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:streeteye_test/features/b_map/hazard_cluster_sheet.dart';
import 'package:streeteye_test/features/b_map/hazard_clusterer.dart';
import 'package:streeteye_test/features/b_map/hazard_detail_modal.dart';
import 'package:streeteye_test/features/c_navigation/flood_detour.dart';
import 'package:streeteye_test/features/c_navigation/route_preview_panel.dart';
import 'package:streeteye_test/features/c_navigation/trip_controller.dart';
import 'package:streeteye_test/services/auth/api_session.dart';
import 'package:streeteye_test/services/contributions/contribution_repository.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import 'package:streeteye_test/services/maps/backend_map_service.dart';
import 'package:streeteye_test/services/maps/map_models.dart';
import 'package:streeteye_test/services/maps/map_service.dart';
import 'package:streeteye_test/services/maps/sample_map_service.dart';
import 'package:streeteye_test/services/offline/offline_route_repository.dart';
import 'package:streeteye_test/services/offline/route_cache_store.dart';
import 'package:streeteye_test/services/offline/route_snapshot.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import 'package:streeteye_test/services/radar/geofence_engine.dart';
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

class _RecordingMapService implements MapService {
  final _inner = SampleMapService();
  final List<GeoPoint> rerouteOrigins = [];
  int planCalls = 0;

  @override
  MapRouteSource get source => MapRouteSource.sample;
  @override
  MapTileStatus get tileStatus => MapTileStatus.sampleFallback;
  @override
  Future<PlaceLocation> getPlace(String refId) => _inner.getPlace(refId);
  @override
  Future<List<PlaceSuggestion>> searchPlaces(String query) => _inner.searchPlaces(query);
  @override
  Future<PlannedRoute> planRoute({
    required GeoPoint origin,
    required PlaceLocation destination,
    required String dataMode,
    List<GeoPoint>? via,
  }) async {
    planCalls++;
    if (planCalls > 1) rerouteOrigins.add(origin);
    final base = await _inner.planRoute(
      origin: origin,
      destination: destination,
      dataMode: dataMode,
    );
    return PlannedRoute(
      routeRevision: 'demo-rev-$planCalls',
      origin: origin,
      destination: destination,
      coordinates: base.coordinates,
      maneuvers: base.maneuvers,
      distanceMeters: base.distanceMeters,
      durationSeconds: base.durationSeconds,
      source: base.source,
      dataMode: dataMode,
    );
  }

  @override
  void dispose() {}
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
  test('B14 Web Mercator clusterer merges nearby pins and separates when zoomed in', () {
    final h1 = HazardPoint(
      id: '1',
      type: 'pothole',
      severity: 'high',
      lat: 10.7704,
      lng: 106.6581,
      alertEligible: true,
    );
    final h2 = HazardPoint(
      id: '2',
      type: 'flood',
      severity: 'medium',
      lat: 10.7720,
      lng: 106.6600,
      alertEligible: true,
    );
    final zoomedOut = clusterHazardsByPixels(
      [h1, h2],
      (h) => projectWebMercator(h.lat, h.lng, 12),
    );
    expect(zoomedOut, hasLength(1));
    expect(zoomedOut.single.items, hasLength(2));
    expect(wouldSeparateAtZoom([h1, h2], 16), isTrue);

    final zoomedIn = clusterHazardsByPixels(
      [h1, h2],
      (h) => projectWebMercator(h.lat, h.lng, 16),
    );
    expect(zoomedIn, hasLength(2));
  });

  testWidgets('B15 HazardClusterSheet lists overlapping items and selects tapped item at 360x800',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final h1 = HazardPoint(
      id: 'c1',
      type: 'pothole',
      severity: 'high',
      lat: 10.770,
      lng: 106.660,
      alertEligible: true,
      status: 'active',
    );
    final h2 = HazardPoint(
      id: 'c2',
      type: 'roadwork',
      severity: 'medium',
      lat: 10.77005,
      lng: 106.66005,
      alertEligible: false,
      status: 'pending',
    );
    HazardPoint? selected;
    var closed = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: HazardClusterSheet(
              hazards: [h1, h2],
              distanceFor: (h) => h.id == 'c1' ? 120 : 180,
              onSelect: (h) => selected = h,
              onClose: () => closed = true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('2 điểm gần nhau'), findsOneWidget);
    expect(find.text('Ổ gà lớn giữa làn'), findsOneWidget);
    expect(find.text('Rào chắn thi công'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Rào chắn thi công'));
    expect(selected?.id, 'c2');
    await tester.tap(find.text('Quay lại bản đồ'));
    expect(closed, isTrue);
  });

  testWidgets('C12–C14 route preview detail hides vote buttons and shows back button',
      (tester) async {
    final repo = ContributionRepository(
      api: StreetEyeApi(client: MockClient((_) async => http.Response('{}', 503))),
      store: ContributionStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      sessions: _Session(),
    );
    addTearDown(repo.dispose);
    final flood = HazardPoint(
      id: 'h-c13',
      type: 'flood',
      severity: 'high',
      lat: 10.774,
      lng: 106.662,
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
              hazard: flood,
              contributions: repo,
              dataMode: 'demo',
              previewOnly: true,
              isSampleRoute: true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Đoạn đường ngập'), findsOneWidget);
    expect(find.text('Dữ liệu minh họa · xem trước khi khởi hành'), findsOneWidget);
    expect(find.text('Vẫn còn'), findsNothing);
    expect(find.text('Đã hết'), findsNothing);
    expect(find.text('Quay lại bản đồ'), findsOneWidget);
  });

  test('C21 reroutes once after 3 consecutive off-route fixes > 40 m and respects 30 s cooldown',
      () async {
    var clock = serverStart;
    final map = _RecordingMapService();
    final snapshotRevs = <String>[];
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      now: () => clock,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
          snapshotRevs.add(rev);
          return http.Response.bytes(
            utf8.encode(jsonEncode(snapshotJson(revision: rev, generatedAt: clock))),
            200,
          );
        }),
      ),
    );
    final gps = StreamController<Position>.broadcast();
    addTearDown(gps.close);
    final bumps = BumpRecorder(openSensor: () => const Stream.empty(), onBump: (_) async {});
    final trip = TripController(
      mapService: map,
      routes: routes,
      location: LocationService(openStream: (_) => gps.stream),
      bumps: bumps,
      audio: _SilentAudio(),
      now: () => clock,
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
      bumps.dispose();
    });

    await trip.previewDestination(SampleMapService.dhqgDestination);
    await trip.startTrip();
    expect(map.planCalls, 1);

    // Off-route (~89 m north of 10.880 segment), slow speed (<= 10 km/h): no reroute.
    for (var i = 0; i < 4; i++) {
      gps.add(_fix(10.8808, 106.7985, speed: 2.0));
      await Future<void>.delayed(Duration.zero);
    }
    expect(trip.rerouteCount, 0);

    // 2 fast off-route fixes: still below 3-fix threshold.
    gps.add(_fix(10.8808, 106.7985, speed: 8.33));
    gps.add(_fix(10.8808, 106.7986, speed: 8.33));
    await Future<void>.delayed(Duration.zero);
    expect(trip.rerouteCount, 0);

    // 3rd consecutive fast off-route fix: triggers reroute ONCE!
    gps.add(_fix(10.8808, 106.7987, speed: 8.33));
    final rerouteDeadline = DateTime.now().add(const Duration(seconds: 3));
    while (!snapshotRevs.contains('demo-rev-2') && DateTime.now().isBefore(rerouteDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(trip.rerouteCount, 1);
    expect(map.rerouteOrigins, hasLength(1));
    expect(map.rerouteOrigins.single.longitude, 106.7987);
    expect(snapshotRevs, contains('demo-rev-2'));

    // 3 more off-route fixes within 30 s cooldown: must NOT reroute again!
    clock = clock.add(const Duration(seconds: 10));
    for (var i = 0; i < 3; i++) {
      gps.add(_fix(10.8808, 106.7988 + i * 0.0001, speed: 8.33));
      await Future<void>.delayed(Duration.zero);
    }
    expect(trip.rerouteCount, 1);
    await trip.endTrip();
  });

  test('C17 coverage check, C3 landmark photo parsing, and C11 flood detour helper', () async {
    // C17: CoverageRegion polygon + ClientConfig + RouteSnapshot covered flag
    final cfg = ClientConfig.fromJson({
      'api_version': 'v1',
      'policy_version': 'p1',
      'confidence_policy_status': 'draft',
      'limits': {
        'max_request_bytes': 1048576,
        'max_route_points': 2000,
        'max_maneuvers': 200,
        'max_route_length_m': 50000,
        'max_snapshot_hazards': 500,
        'max_snapshot_cues': 200,
        'max_page_size': 200,
        'snapshot_ttl_seconds': 1800,
      },
      'experimental': {
        'max_accuracy_m': 30,
        'future_clock_skew_seconds': 300,
        'route_corridor_m': 50,
        'quick_flag_timeout_seconds': 4,
        'verification_timeout_seconds': 5,
      },
      'coverage_regions': [
        {
          'key': 'bk',
          'boundary': {
            'type': 'Polygon',
            'coordinates': [
              [
                [106.656, 10.7689],
                [106.6662, 10.7689],
                [106.6662, 10.7788],
                [106.656, 10.7788],
                [106.656, 10.7689],
              ]
            ],
          },
        },
      ],
    });
    expect(cfg.isPointCovered(10.7725, 106.6580), isTrue);
    expect(cfg.isPointCovered(10.7725, 106.6980), isFalse);

    final uncoveredSnap = RouteSnapshot.fromJson({
      ...snapshotJson(revision: 'r1'),
      'covered': false,
    });
    expect(uncoveredSnap.covered, isFalse);

    // C3: TurnCuePoint image parsing & expiry
    final cue = TurnCuePoint.fromJson({
      'maneuver_id': 'm1',
      'cue': {
        'landmark_name_vi': 'Giao lộ Tô Hiến Thành',
        'instruction_vi': 'Rẽ trái vào Tô Hiến Thành',
        'turn_location': {'latitude': 10.7704, 'longitude': 106.6581},
        'approach_bearing': 163.3,
        'bearing_tolerance_deg': 30,
        'images': [
          {
            'url': 'https://images.mapillary.example/turn.jpg',
            'attribution': '© Mapillary',
            'url_expires_at': '2026-12-23T05:00:00.000Z',
          }
        ],
      },
    });
    expect(cue.liveImageUrl(DateTime.utc(2026, 12, 23, 4)), 'https://images.mapillary.example/turn.jpg');
    expect(cue.liveImageUrl(DateTime.utc(2026, 12, 23, 6)), isNull);
    expect(cue.imageAttribution, '© Mapillary');

    // C11: perpendicular detour point ~180 m from flood
    const route = [
      GeoPoint(latitude: 10.770, longitude: 106.658),
      GeoPoint(latitude: 10.770, longitude: 106.662),
    ];
    final flood = HazardPoint(
      id: 'f1',
      type: 'flood',
      severity: 'high',
      lat: 10.770,
      lng: 106.660,
      alertEligible: true,
    );
    final via = computeDetourViaPoint(flood, route, offsetMeters: 180);
    expect(via, isNotNull);
    final dist = GeofenceEngine.haversineMeters(flood.lat, flood.lng, via!.latitude, via.longitude);
    expect(dist, inInclusiveRange(165, 195));

    // BackendMapService sends `via` ONLY when caller provides it
    Map<String, dynamic>? sentBody;
    final maps = BackendMapService(
      baseUrl: 'https://api.test',
      client: MockClient((req) async {
        sentBody = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'route_revision': 'vm-1',
            'paths': [
              {
                'distance': 500,
                'time': 60000,
                'points': {
                  'type': 'LineString',
                  'coordinates': [
                    [106.658, 10.770],
                    [106.660, 10.770],
                  ],
                },
                'instructions': [],
              }
            ],
          }),
          200,
        );
      }),
    );
    await maps.planRoute(
      origin: route.first,
      destination: SampleMapService.q10Destination,
      dataMode: 'demo',
    );
    expect(sentBody!.containsKey('via'), isFalse);
    await maps.planRoute(
      origin: route.first,
      destination: SampleMapService.q10Destination,
      dataMode: 'demo',
      via: [via],
    );
    expect(sentBody!['via'], hasLength(1));
    maps.dispose();
  });

  testWidgets('RoutePreviewPanel shows C17 uncovered notice and C11 flood warning', (tester) async {
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(jsonEncode({
              ...snapshotJson(revision: 'demo-outside-1'),
              'covered': false,
              'hazards': [
                {
                  'hazard_id': 'hf1',
                  'hazard_type': 'flood',
                  'severity': 'high',
                  'location': {'latitude': 10.7725, 'longitude': 106.698},
                  'alert_eligible': true,
                },
              ],
            })),
            200,
          ),
        ),
      ),
    );
    final trip = TripController(
      mapService: SampleMapService(),
      routes: routes,
      location: LocationService(openStream: (_) => const Stream.empty()),
      bumps: BumpRecorder(openSensor: () => const Stream.empty(), onBump: (_) async {}),
      audio: _SilentAudio(),
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
    });

    await tester.runAsync(() => trip.previewDestination(SampleMapService.outsidePilotDestination));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: RoutePreviewPanel(
            trip: trip,
            onStart: () {},
            onRetry: () {},
            onCancel: () {},
          ),
        ),
      ),
    );
    expect(find.textContaining('Chưa có dữ liệu cho tuyến này'), findsOneWidget);
    expect(find.textContaining('Tuyến đi qua 1 điểm ngập'), findsOneWidget);
  });
}
