import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:streeteye_test/services/contributions/contribution.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import '../helpers/temp_database.dart';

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
}
