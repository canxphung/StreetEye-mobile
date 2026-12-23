import 'package:sqflite/sqflite.dart';
import 'contribution.dart';

/// SQLite storage for bumps awaiting review, contributions awaiting upload,
/// and completed local trip summaries (F1/F2).
///
/// Everything is written as soon as it happens, so a killed app or a dead
/// battery loses nothing. Only bumps confirmed by the rider ever leave the
/// device; `trips` stays strictly local.
class ContributionStore {
  ContributionStore({this._factory, this._path = 'streeteye_contributions.db'});

  /// Unreviewed bumps are dropped after this.
  static const candidateLifetime = Duration(hours: 24);

  /// Sent and rejected items stay this long so the UI can show what happened.
  static const resultLifetime = Duration(hours: 24);

  /// Queued items older than this are dropped: the server's evidence window
  /// for potholes is 7 days, so later they would no longer count.
  static const queueLifetime = Duration(days: 7);

  final DatabaseFactory? _factory;
  final String _path;
  Future<Database>? _db;

  Future<Database> _open() => _db ??= (_factory ?? databaseFactory).openDatabase(
        _path,
        options: OpenDatabaseOptions(
          version: 4,
          // sqflite shares one connection per path by default, so closing a
          // disposed store would also close the one that replaced it.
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
                method TEXT NOT NULL DEFAULT 'POST',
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
            await db.execute('''
              CREATE TABLE photo_outbox(
                id TEXT PRIMARY KEY,
                report_id TEXT NOT NULL,
                local_path TEXT NOT NULL,
                mime_type TEXT NOT NULL,
                status TEXT NOT NULL,
                owner TEXT,
                attempts INTEGER NOT NULL,
                photo_no INTEGER,
                moderation_status TEXT,
                error_code TEXT,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
              )''');
          },
          onUpgrade: (db, oldVersion, newVersion) async {
            if (oldVersion < 2) {
              await db.execute('ALTER TABLE bump_candidates ADD COLUMN trip_id TEXT');
            }
            if (oldVersion < 3) {
              await db.execute('''
                CREATE TABLE IF NOT EXISTS trips(
                  id TEXT PRIMARY KEY,
                  destination_name TEXT NOT NULL,
                  route_source TEXT NOT NULL,
                  started_at INTEGER NOT NULL,
                  ended_at INTEGER NOT NULL,
                  distance_m REAL NOT NULL,
                  bump_count INTEGER NOT NULL,
                  reviewed INTEGER NOT NULL DEFAULT 0
                )''');
            }
            if (oldVersion < 4) {
              await db.execute(
                "ALTER TABLE outbox ADD COLUMN method TEXT NOT NULL DEFAULT 'POST'",
              );
              await db.execute('''
                CREATE TABLE IF NOT EXISTS photo_outbox(
                  id TEXT PRIMARY KEY,
                  report_id TEXT NOT NULL,
                  local_path TEXT NOT NULL,
                  mime_type TEXT NOT NULL,
                  status TEXT NOT NULL,
                  owner TEXT,
                  attempts INTEGER NOT NULL,
                  photo_no INTEGER,
                  moderation_status TEXT,
                  error_code TEXT,
                  created_at INTEGER NOT NULL,
                  updated_at INTEGER NOT NULL
                )''');
            }
          },
        ),
      );

  Future<void> addCandidate(BumpCandidate bump) async {
    final db = await _open();
    await db.insert('bump_candidates', bump.toRow(), conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<List<BumpCandidate>> candidates() async {
    final db = await _open();
    final rows = await db.query('bump_candidates', orderBy: 'observed_at, id');
    return rows.map(BumpCandidate.fromRow).toList();
  }

  /// Returns unreviewed bumps recorded during one specific trip, oldest first.
  Future<List<BumpCandidate>> candidatesForTrip(String tripId) async {
    final db = await _open();
    final rows = await db.query(
      'bump_candidates',
      where: 'trip_id = ?',
      whereArgs: [tripId],
      orderBy: 'observed_at, id',
    );
    return rows.map(BumpCandidate.fromRow).toList();
  }

  Future<void> dismissCandidate(String id) async {
    final db = await _open();
    await db.delete('bump_candidates', where: 'id = ?', whereArgs: [id]);
  }

  /// Moves a bump into the outbox in one transaction, so it can be neither
  /// lost nor queued twice. Returns null if it was already confirmed or dismissed.
  Future<OutboxItem?> confirmCandidate(
    String id,
    OutboxItem Function(BumpCandidate bump) build,
    DateTime now,
  ) async {
    final db = await _open();
    return db.transaction((txn) async {
      final rows = await txn.query('bump_candidates', where: 'id = ?', whereArgs: [id]);
      if (rows.isEmpty) return null;
      final item = build(BumpCandidate.fromRow(rows.single));
      await txn.delete('bump_candidates', where: 'id = ?', whereArgs: [id]);
      await txn.insert('outbox', item.toRow(now), conflictAlgorithm: ConflictAlgorithm.ignore);
      return item;
    });
  }

  /// Adding an id that is already in the outbox does nothing.
  Future<void> enqueue(OutboxItem item, DateTime now) async {
    final db = await _open();
    await db.insert('outbox', item.toRow(now), conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<List<OutboxItem>> items() async {
    final db = await _open();
    final rows = await db.query('outbox', orderBy: 'created_at, id');
    return rows.map(OutboxItem.fromRow).toList();
  }

  /// Queued items that [owner] may send: theirs, plus those never sent by anyone.
  Future<List<OutboxItem>> sendable(String owner) async {
    final db = await _open();
    final rows = await db.query(
      'outbox',
      where: "status = 'queued' AND (owner IS NULL OR owner = ?)",
      whereArgs: [owner],
      orderBy: 'created_at, id',
    );
    return rows.map(OutboxItem.fromRow).toList();
  }

  /// Ties an item to the account it is about to be sent as, before the first
  /// request goes out. Returns false if another account already owns it.
  Future<bool> claim(String id, String owner, DateTime now) async {
    final db = await _open();
    await db.update(
      'outbox',
      {'owner': owner, 'updated_at': now.millisecondsSinceEpoch},
      where: 'id = ? AND owner IS NULL',
      whereArgs: [id],
    );
    final rows = await db.query('outbox', columns: ['owner'], where: 'id = ?', whereArgs: [id]);
    return rows.isNotEmpty && rows.single['owner'] == owner;
  }

  Future<void> recordAttempt(String id, DateTime now) async {
    final db = await _open();
    await db.rawUpdate(
      'UPDATE outbox SET attempts = attempts + 1, updated_at = ? WHERE id = ?',
      [now.millisecondsSinceEpoch, id],
    );
  }

  Future<void> markSent(String id, String receipt, DateTime now) =>
      _finish(id, OutboxStatus.sent, receipt, now);

  Future<void> markRejected(String id, String reason, DateTime now) =>
      _finish(id, OutboxStatus.rejected, reason, now);

  Future<void> _finish(String id, OutboxStatus status, String result, DateTime now) async {
    final db = await _open();
    await db.update(
      'outbox',
      {'status': status.name, 'result': result, 'updated_at': now.millisecondsSinceEpoch},
      where: "id = ? AND status = 'queued'",
      whereArgs: [id],
    );
  }

  Future<void> saveTrip(TripRecord trip) async {
    final db = await _open();
    await db.insert('trips', trip.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Returns local trip history, newest first.
  Future<List<TripRecord>> trips() async {
    final db = await _open();
    final rows = await db.query('trips', orderBy: 'ended_at DESC, id DESC');
    return rows.map(TripRecord.fromRow).toList();
  }

  Future<void> markTripReviewed(String id) async {
    final db = await _open();
    await db.update('trips', {'reviewed': 1}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> addPhoto(PhotoOutboxItem photo, DateTime now) async {
    final db = await _open();
    await db.insert('photo_outbox', photo.toRow(now), conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<List<PhotoOutboxItem>> photos() async {
    final db = await _open();
    final rows = await db.query('photo_outbox', orderBy: 'created_at, id');
    return rows.map(PhotoOutboxItem.fromRow).toList();
  }

  Future<List<PhotoOutboxItem>> sendablePhotos(String owner) async {
    final db = await _open();
    final rows = await db.query(
      'photo_outbox',
      where: "status = 'queued' AND (owner IS NULL OR owner = ?)",
      whereArgs: [owner],
      orderBy: 'created_at, id',
    );
    return rows.map(PhotoOutboxItem.fromRow).toList();
  }

  Future<bool> claimPhoto(String id, String owner, DateTime now) async {
    final db = await _open();
    await db.update(
      'photo_outbox',
      {'owner': owner, 'updated_at': now.millisecondsSinceEpoch},
      where: 'id = ? AND owner IS NULL',
      whereArgs: [id],
    );
    final rows = await db.query('photo_outbox', columns: ['owner'], where: 'id = ?', whereArgs: [id]);
    return rows.isNotEmpty && rows.single['owner'] == owner;
  }

  Future<void> recordPhotoAttempt(String id, DateTime now) async {
    final db = await _open();
    await db.rawUpdate(
      'UPDATE photo_outbox SET attempts = attempts + 1, updated_at = ? WHERE id = ?',
      [now.millisecondsSinceEpoch, id],
    );
  }

  Future<void> markPhotoSent(
    String id, {
    required int photoNo,
    required String moderationStatus,
    required DateTime now,
  }) async {
    final db = await _open();
    await db.update(
      'photo_outbox',
      {
        'status': PhotoOutboxStatus.sent.name,
        'photo_no': photoNo,
        'moderation_status': moderationStatus,
        'error_code': null,
        'updated_at': now.millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> markPhotoFailed(String id, String errorCode, DateTime now) async {
    final db = await _open();
    await db.update(
      'photo_outbox',
      {
        'status': PhotoOutboxStatus.failed.name,
        'error_code': errorCode,
        'updated_at': now.millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> resetPhotoForRetry(String id, DateTime now) async {
    final db = await _open();
    await db.update(
      'photo_outbox',
      {
        'status': PhotoOutboxStatus.queued.name,
        'error_code': null,
        'updated_at': now.millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> prune(DateTime now) async {
    final db = await _open();
    int before(Duration age) => now.subtract(age).millisecondsSinceEpoch;
    await db.delete('bump_candidates',
        where: 'observed_at < ?', whereArgs: [before(candidateLifetime)]);
    await db.delete('outbox',
        where: "status <> 'queued' AND updated_at < ?", whereArgs: [before(resultLifetime)]);
    await db.delete('outbox', where: 'created_at < ?', whereArgs: [before(queueLifetime)]);
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    await (await db)?.close();
  }
}
