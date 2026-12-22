import 'package:sqflite/sqflite.dart';

/// Lightweight SQLite key-value store for local app flags (e.g. A1 onboarding).
///
/// Kept in its own database so route cache and outbox schemas stay untouched.
class AppPrefsStore {
  AppPrefsStore({this._factory, this._path = 'streeteye_prefs.db'});

  static const onboardingSeenKey = 'onboarding_seen';

  final DatabaseFactory? _factory;
  final String _path;
  Future<Database>? _db;
  Map<String, String> _cache = {};
  bool _loaded = false;

  bool get isLoaded => _loaded;

  bool get onboardingSeen => _cache[onboardingSeenKey] == 'true';

  Future<Database> _open() => _db ??= (_factory ?? databaseFactory).openDatabase(
        _path,
        options: OpenDatabaseOptions(
          version: 1,
          singleInstance: false,
          onCreate: (db, _) => db.execute('''
            CREATE TABLE app_prefs(
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )'''),
        ),
      );

  /// Loads every stored preference into memory.
  Future<void> load() async {
    final db = await _open();
    final rows = await db.query('app_prefs');
    _cache = {
      for (final row in rows) row['key'] as String: row['value'] as String,
    };
    _loaded = true;
  }

  Future<void> setString(String key, String value) async {
    _cache[key] = value;
    final db = await _open();
    await db.insert(
      'app_prefs',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  String? getString(String key) => _cache[key];

  Future<void> setBool(String key, bool value) => setString(key, value ? 'true' : 'false');

  bool getBool(String key, {bool defaultValue = false}) {
    final raw = _cache[key];
    if (raw == null) return defaultValue;
    return raw == 'true';
  }

  Future<void> setOnboardingSeen(bool seen) => setBool(onboardingSeenKey, seen);

  Future<void> close() async {
    final db = _db;
    _db = null;
    await (await db)?.close();
  }
}
