import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:streeteye_test/services/contributions/contribution.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import 'package:streeteye_test/services/offline/route_cache_store.dart';
import 'package:streeteye_test/services/offline/route_snapshot.dart';
import 'package:streeteye_test/services/sensors/bump_recorder.dart';
import '../../helpers/route_fixtures.dart';
import '../../helpers/temp_database.dart';

Position _pos() => Position(
      longitude: 106.799,
      latitude: 10.880,
      timestamp: DateTime.utc(2026, 12, 22, 10),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 90,
      headingAccuracy: 5,
      speed: 7,
      speedAccuracy: 0,
    );

void main() {
  test('ContributionStore migrates v1 to v2 and filters candidates by tripId', () async {
    final path = tempDatabasePath();
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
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
              peak_accel_g REAL NOT NULL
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
          await db.insert('bump_candidates', {
            'id': 'legacy',
            'observed_at': DateTime.utc(2026, 12, 22).millisecondsSinceEpoch,
            'latitude': 10.88,
            'longitude': 106.799,
            'accuracy_m': 5.0,
            'heading_deg': 90.0,
            'speed_kmh': 20.0,
            'peak_accel_g': 2.7,
          });
        },
      ),
    );
    await db.close();

    final store = ContributionStore(factory: databaseFactoryFfi, path: path);
    addTearDown(store.close);

    final now = DateTime.utc(2026, 12, 22, 1);
    await store.addCandidate(BumpCandidate(
      id: 't1-b1',
      observedAt: now,
      latitude: 10.88,
      longitude: 106.799,
      accuracyM: 5,
      headingDeg: 90,
      speedKmh: 20,
      peakG: 2.8,
      tripId: 'trip-1',
    ));
    await store.addCandidate(BumpCandidate(
      id: 't2-b1',
      observedAt: now,
      latitude: 10.77,
      longitude: 106.659,
      accuracyM: 5,
      headingDeg: 90,
      speedKmh: 20,
      peakG: 3.1,
      tripId: 'trip-2',
    ));

    expect((await store.candidates()).map((b) => b.id), unorderedEquals(['legacy', 't1-b1', 't2-b1']));
    expect((await store.candidatesForTrip('trip-1')).map((b) => b.id), ['t1-b1']);
    expect((await store.candidatesForTrip('trip-2')).map((b) => b.id), ['t2-b1']);
  });

  test('RouteCacheStore preserves tripId across restarts', () async {
    final path = tempDatabasePath();
    final store = RouteCacheStore(factory: databaseFactoryFfi, path: path);
    addTearDown(store.close);

    await store.save(CachedRoute(
      request: routeRequest(),
      snapshot: RouteSnapshot.fromJson(snapshotJson()),
      receivedAt: serverStart,
      tripId: 'trip-resume-1',
    ));
    await store.close();

    final reopened = RouteCacheStore(factory: databaseFactoryFfi, path: path);
    addTearDown(reopened.close);
    expect((await reopened.load())!.tripId, 'trip-resume-1');
  });

  test('BumpRecorder.endTrip waits for in-flight saves before returning', () async {
    final saveCompleter = Completer<void>();
    BumpCandidate? saved;
    final sensor = StreamController<AccelSample>();
    addTearDown(sensor.close);

    var clock = DateTime.utc(2026, 12, 22, 10);
    final recorder = BumpRecorder(
      openSensor: () => sensor.stream,
      now: () => clock,
      onBump: (bump) async {
        await saveCompleter.future;
        saved = bump;
      },
    );
    addTearDown(recorder.dispose);

    recorder.startTrip(tripId: 'trip-await');
    for (var i = 0; i < 40; i++) {
      clock = clock.add(const Duration(milliseconds: 100));
      sensor.add(const AccelSample(0, 0, 9.80665));
      await Future<void>.delayed(Duration.zero);
    }
    // Keep the GPS fix fresh (< maxFixAge 3s) when the spike arrives.
    recorder.addFix(_pos());
    clock = clock.add(const Duration(milliseconds: 20));
    sensor.add(const AccelSample(0, 0, 30.0));
    await Future<void>.delayed(Duration.zero);

    var ended = false;
    final endFuture = recorder.endTrip().then((_) => ended = true);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(ended, isFalse);

    saveCompleter.complete();
    await endFuture;
    expect(ended, isTrue);
    expect(saved?.tripId, 'trip-await');
  });
}
