import 'dart:convert';
import 'package:sqflite/sqflite.dart';
import 'route_snapshot.dart';

/// Keeps the current route in SQLite so alerts survive lost signal and app restarts.
///
/// Only one route is stored: the app must not build up a history of trips.
class RouteCacheStore {
  RouteCacheStore({this._factory, this._path = 'streeteye_offline.db'});

  final DatabaseFactory? _factory;
  final String _path;
  Future<Database>? _db;

  Future<Database> _open() => _db ??= (_factory ?? databaseFactory).openDatabase(
        _path,
        options: OpenDatabaseOptions(
          version: 2,
          onCreate: (db, _) => db.execute('''
            CREATE TABLE route_cache(
              slot INTEGER PRIMARY KEY CHECK (slot = 1),
              request TEXT NOT NULL,
              snapshot TEXT NOT NULL,
              received_at INTEGER NOT NULL,
              trip_id TEXT
            )'''),
          onUpgrade: (db, oldVersion, newVersion) async {
            if (oldVersion < 2) {
              await db.execute('ALTER TABLE route_cache ADD COLUMN trip_id TEXT');
            }
          },
        ),
      );

  /// Replaces the stored route in a single statement, so a crash cannot leave half of it.
  Future<void> save(CachedRoute route) async {
    final db = await _open();
    await db.insert(
      'route_cache',
      {
        'slot': 1,
        'request': jsonEncode(route.request.toJson()),
        'snapshot': jsonEncode(route.snapshot.json),
        'received_at': route.receivedAt.millisecondsSinceEpoch,
        'trip_id': route.tripId,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Returns null when nothing is stored or the stored row can no longer be read.
  Future<CachedRoute?> load() async {
    final db = await _open();
    final rows = await db.query('route_cache');
    if (rows.isEmpty) return null;
    final row = rows.single;
    try {
      return CachedRoute(
        request: RouteRequest.fromJson(
            jsonDecode(row['request'] as String) as Map<String, dynamic>),
        snapshot: RouteSnapshot.fromJson(jsonDecode(row['snapshot'] as String)),
        receivedAt: DateTime.fromMillisecondsSinceEpoch(row['received_at'] as int),
        tripId: row['trip_id'] as String?,
      );
    } on FormatException {
      await clear();
    } on TypeError {
      await clear();
    }
    return null;
  }

  Future<void> clear() async {
    final db = await _open();
    await db.delete('route_cache');
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    await (await db)?.close();
  }
}
