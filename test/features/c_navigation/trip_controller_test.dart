import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streeteye_test/features/c_navigation/trip_controller.dart';
import 'package:streeteye_test/services/maps/map_models.dart';
import 'package:streeteye_test/services/maps/map_service.dart';
import 'package:streeteye_test/services/maps/sample_map_service.dart';
import 'package:streeteye_test/services/offline/offline_route_repository.dart';
import 'package:streeteye_test/services/offline/route_cache_store.dart';
import 'package:streeteye_test/services/offline/streeteye_api.dart';
import 'package:streeteye_test/services/radar/location_service.dart';
import 'package:streeteye_test/services/radar/radar_models.dart';
import 'package:streeteye_test/services/sensors/bump_recorder.dart';
import '../../helpers/route_fixtures.dart';
import '../../helpers/temp_database.dart';

class _FakeAudio implements TripAudio {
  @override
  bool muted = false;
  int stopped = 0;
  final List<String> spoken = [];

  @override
  Future<void> init() async {}

  @override
  void enqueue(String text) => spoken.add(text);

  @override
  void speakHazard(HazardPoint hazard) => spoken.add(hazard.type);

  @override
  Future<void> stop() async => stopped++;
}

class _ControllableMapService implements MapService {
  _ControllableMapService(this._handler);
  final Future<PlannedRoute> Function(PlaceLocation dest) _handler;
  final _inner = SampleMapService();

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
  }) =>
      _handler(destination);
  @override
  void dispose() {}
}

Position _fix(double lat, double lng) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.utc(2026, 12, 23),
      accuracy: 30,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

/// A Bách Khoa address, outside both demo regions, so the route origin comes from the rider.
const _realPlace = PlaceLocation(
  refId: 'auto:bk',
  name: 'Đại học Bách khoa',
  address: '268 Lý Thường Kiệt',
  point: GeoPoint(latitude: 10.7725, longitude: 106.6580),
  source: MapRouteSource.live,
);

/// Polls real time until [done] holds, for work started with `unawaited` that a test cannot await.
Future<void> _until(bool Function() done, {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out after $timeout');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Preview keeps data in memory; cancel never starts GPS, sensors, or cache', () async {
    final gpsController = StreamController<Position>.broadcast();
    addTearDown(gpsController.close);
    var gpsOpens = 0;
    var snapshotCalls = 0;
    final store = RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath());
    final routes = OfflineRouteRepository(
      store: store,
      now: () => serverStart,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((_) async {
          snapshotCalls++;
          return http.Response.bytes(utf8.encode(jsonEncode(snapshotJson(revision: 'demo-dhqg-1'))), 200);
        }),
      ),
    );
    final location = LocationService(openStream: (_) {
      gpsOpens++;
      return gpsController.stream;
    });
    final bumps = BumpRecorder(
      openSensor: () => const Stream.empty(),
      onBump: (_) async {},
    );
    final audio = _FakeAudio();
    final trip = TripController(
      mapService: SampleMapService(),
      routes: routes,
      location: location,
      bumps: bumps,
      audio: audio,
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
      bumps.dispose();
    });

    await trip.previewDestination(SampleMapService.dhqgDestination);
    expect(trip.phase, TripPhase.preview);
    expect(snapshotCalls, 1);
    expect(trip.visibleHazards, hasLength(1));
    expect(gpsOpens, 0);
    expect(bumps.recording, isFalse);
    expect(await store.load(), isNull);

    trip.cancelPreview();
    expect(trip.phase, TripPhase.idle);
    expect(trip.previewRoute, isNull);
    expect(trip.visibleHazards, isEmpty);
    expect(gpsOpens, 0);
    expect(bumps.recording, isFalse);
  });

  test('Late preview response from old destination cannot overwrite newer destination (T06)', () async {
    final slowDhqg = Completer<PlannedRoute>();
    final sample = SampleMapService();
    final map = _ControllableMapService((dest) async {
      if (dest.refId == 'sample-dhqg') return slowDhqg.future;
      return sample.planRoute(origin: SampleMapService.q10Origin, destination: dest, dataMode: 'demo');
    });
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      now: () => serverStart,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
          return http.Response.bytes(utf8.encode(jsonEncode(snapshotJson(revision: rev))), 200);
        }),
      ),
    );
    final trip = TripController(
      mapService: map,
      routes: routes,
      location: LocationService(openStream: (_) => const Stream.empty()),
      bumps: BumpRecorder(openSensor: () => const Stream.empty(), onBump: (_) async {}),
      audio: _FakeAudio(),
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
    });

    final first = trip.previewDestination(SampleMapService.dhqgDestination);
    await trip.previewDestination(SampleMapService.q10Destination);
    slowDhqg.complete(await sample.planRoute(
      origin: SampleMapService.dhqgOrigin,
      destination: SampleMapService.dhqgDestination,
      dataMode: 'demo',
    ));
    await first;

    expect(trip.previewRoute!.destination.refId, 'sample-q10');
    expect(trip.previewRoute!.routeRevision, 'demo-q10-1');
  });

  test('Distinguishes snapshot error from route planning error (K02)', () async {
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => http.Response('{}', 503)),
      ),
    );
    final trip = TripController(
      mapService: SampleMapService(),
      routes: routes,
      location: LocationService(openStream: (_) => const Stream.empty()),
      bumps: BumpRecorder(openSensor: () => const Stream.empty(), onBump: (_) async {}),
      audio: _FakeAudio(),
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
    });

    await trip.previewDestination(SampleMapService.dhqgDestination);
    expect(trip.previewRoute, isNotNull);
    expect(trip.previewRouteError, isNull);
    expect(trip.previewSnapshotError, isA<ApiException>());
  });

  test('End trip guards double tap, stops GPS/audio, clears cache, and expires alerts (C10)', () async {
    var clock = serverStart;
    var offline = false;
    final store = RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath());
    final routes = OfflineRouteRepository(
      store: store,
      now: () => clock,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          if (offline) return http.Response('{}', 503);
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
    final audio = _FakeAudio();
    final bumps = BumpRecorder(openSensor: () => const Stream.empty(), onBump: (_) async {});
    final trip = TripController(
      mapService: SampleMapService(),
      routes: routes,
      location: LocationService(openStream: (_) => gps.stream),
      bumps: bumps,
      audio: audio,
      now: () => clock,
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
      bumps.dispose();
    });

    await trip.previewDestination(SampleMapService.dhqgDestination);
    await trip.startTrip();
    expect(trip.phase, TripPhase.active);
    expect(bumps.recording, isTrue);

    // Wait until the snapshot is loaded and written to SQLite, then feed a GPS fix approaching h1.
    // A fixed delay is not enough on slower CI disks: if the first save is still running,
    // refresh() below returns at once without notifying, so the expiry is never announced.
    await _until(() => routes.status == RouteDataStatus.fresh && !routes.isRefreshing);
    gps.add(Position(
      longitude: 106.7985,
      latitude: 10.880,
      timestamp: clock,
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 90,
      headingAccuracy: 5,
      speed: 7,
      speedAccuracy: 0,
    ));
    await Future<void>.delayed(Duration.zero);
    expect(trip.activeHazardAlert?.id, 'h1');
    expect(audio.spoken, contains('pothole'));

    // Expire snapshot while offline (C10): active alert must clear immediately.
    offline = true;
    clock = serverStart.add(const Duration(minutes: 31));
    await routes.refresh();
    expect(routes.status, RouteDataStatus.expired);
    expect(trip.activeHazardAlert, isNull);

    // Double-tap endTrip returns same summary and stops cleanly.
    final f1 = trip.endTrip();
    final f2 = trip.endTrip();
    final results = await Future.wait([f1, f2]);
    expect(results[0]!.tripId, results[1]!.tripId);
    expect(trip.phase, TripPhase.review);
    expect(bumps.recording, isFalse);
    expect(audio.stopped, greaterThanOrEqualTo(1));
    expect(await store.load(), isNull);
  });

  test('A hazard alert clears once the rider has passed the point, not 120 m later', () async {
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      now: () => serverStart,
      api: StreetEyeApi(
        baseUrl: 'https://api.test',
        client: MockClient((req) async {
          final rev = (jsonDecode(req.body) as Map)['route_revision'] as String;
          return http.Response.bytes(utf8.encode(jsonEncode(snapshotJson(revision: rev, generatedAt: serverStart))), 200);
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
      audio: _FakeAudio(),
      now: () => serverStart,
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
      bumps.dispose();
    });
    // Riding east along 10.880; the fixture's h1 pothole sits at 106.799.
    Future<void> ride(double lng, {double speed = 7}) async {
      gps.add(Position(
        longitude: lng,
        latitude: 10.880,
        timestamp: serverStart,
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 90,
        headingAccuracy: 5,
        speed: speed,
        speedAccuracy: 0,
      ));
      await Future<void>.delayed(Duration.zero);
    }

    await trip.previewDestination(SampleMapService.dhqgDestination);
    await trip.startTrip();
    await _until(() => routes.status == RouteDataStatus.fresh && !routes.isRefreshing);

    await ride(106.7985); // 55 m before
    expect(trip.activeHazardAlert?.id, 'h1');
    await ride(106.79905); // 5 m past: still on top of it
    expect(trip.activeHazardAlert?.id, 'h1');
    await ride(106.7992, speed: 0); // 22 m past but stopped: heading is not trusted
    expect(trip.activeHazardAlert?.id, 'h1');
    await ride(106.7992); // 22 m past and moving away
    expect(trip.activeHazardAlert, isNull);
    await ride(106.7993); // no second alert for the same pothole
    expect(trip.activeHazardAlert, isNull);
  });

  TripController locatingTrip(Future<Position?> Function() locate) {
    final routes = OfflineRouteRepository(
      store: RouteCacheStore(factory: databaseFactoryFfi, path: tempDatabasePath()),
      api: StreetEyeApi(baseUrl: 'https://api.test', client: MockClient((_) async => http.Response('{}', 503))),
    );
    final trip = TripController(
      mapService: SampleMapService(),
      routes: routes,
      location: LocationService(openStream: (_) => const Stream.empty(), locate: locate),
      bumps: BumpRecorder(openSensor: () => const Stream.empty(), onBump: (_) async {}),
      audio: _FakeAudio(),
    );
    addTearDown(() {
      trip.dispose();
      routes.dispose();
    });
    return trip;
  }

  test('B2 gets one position without a trip, and a real destination is routed from it', () async {
    var asked = 0;
    final trip = locatingTrip(() async {
      asked++;
      return _fix(10.7680, 106.6668);
    });

    await Future.wait([trip.refreshLocation(), trip.refreshLocation()]);
    expect(asked, 1, reason: 'concurrent callers share one request');
    expect(trip.phase, TripPhase.idle);
    expect(trip.lastPosition?.latitude, 10.7680);
    expect(trip.locationIssue, isNull);

    await trip.previewDestination(_realPlace);
    expect(trip.visibleRoutePoints.first, const GeoPoint(latitude: 10.7680, longitude: 106.6668));
  });

  test('Previewing a real place asks for a position first when there is none', () async {
    final trip = locatingTrip(() async => _fix(10.7700, 106.6600));
    await trip.previewDestination(_realPlace);
    expect(trip.visibleRoutePoints.first, const GeoPoint(latitude: 10.7700, longitude: 106.6600));
  });

  test('Demo destinations keep their demo origin whatever the GPS says', () async {
    final trip = locatingTrip(() async => _fix(10.7700, 106.6600));
    await trip.refreshLocation();
    await trip.previewDestination(SampleMapService.dhqgDestination);
    expect(trip.visibleRoutePoints.first, SampleMapService.dhqgOrigin);
  });

  test('Location switched off is reported; without any position the route falls back to the demo origin', () async {
    final trip = locatingTrip(() async => throw const LocationServiceDisabledException());
    await trip.refreshLocation();
    expect(trip.locationIssue, LocationIssue.servicesOff);
    expect(trip.lastPosition, isNull);

    await trip.previewDestination(_realPlace);
    expect(trip.visibleRoutePoints.first, SampleMapService.dhqgOrigin);
  });

}
