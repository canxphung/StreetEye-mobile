import 'package:sqflite/sqflite.dart';

/// Persisted Supabase Auth session tokens for one anonymous or signed-in user.
class StoredAuthSession {
  const StoredAuthSession({
    required this.userId,
    required this.accessToken,
    required this.refreshToken,
    this.expiresAt,
    this.email,
    this.isAnonymous = true,
  });

  factory StoredAuthSession.fromRow(Map<String, Object?> row) => StoredAuthSession(
        userId: row['user_id'] as String,
        accessToken: row['access_token'] as String,
        refreshToken: row['refresh_token'] as String,
        expiresAt: row['expires_at'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(row['expires_at'] as int, isUtc: true),
        email: row['email'] as String?,
        isAnonymous: (row['is_anonymous'] as int? ?? 1) != 0,
      );

  final String userId;
  final String accessToken;
  final String refreshToken;
  final DateTime? expiresAt;
  final String? email;
  final bool isAnonymous;

  bool isExpiredAt(DateTime now, {Duration leeway = const Duration(seconds: 30)}) {
    final expiresAt = this.expiresAt;
    if (expiresAt == null) return false;
    return !expiresAt.isAfter(now.add(leeway));
  }

  Map<String, Object?> toRow() => {
        'slot': 1,
        'user_id': userId,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at': expiresAt?.millisecondsSinceEpoch,
        'email': email,
        'is_anonymous': isAnonymous ? 1 : 0,
      };
}

/// SQLite single-slot store so the guest session survives app restarts.
class SessionStore {
  SessionStore({this._factory, this._path = 'streeteye_session.db'});

  final DatabaseFactory? _factory;
  final String _path;
  Future<Database>? _db;

  Future<Database> _open() => _db ??= (_factory ?? databaseFactory).openDatabase(
        _path,
        options: OpenDatabaseOptions(
          version: 2,
          singleInstance: false,
          onCreate: (db, _) => db.execute('''
            CREATE TABLE auth_session(
              slot INTEGER PRIMARY KEY CHECK (slot = 1),
              user_id TEXT NOT NULL,
              access_token TEXT NOT NULL,
              refresh_token TEXT NOT NULL,
              expires_at INTEGER,
              email TEXT,
              is_anonymous INTEGER NOT NULL DEFAULT 1
            )'''),
          onUpgrade: (db, oldVersion, _) async {
            if (oldVersion < 2) {
              await db.execute('ALTER TABLE auth_session ADD COLUMN email TEXT');
              await db.execute(
                'ALTER TABLE auth_session ADD COLUMN is_anonymous INTEGER NOT NULL DEFAULT 1',
              );
            }
          },
        ),
      );

  Future<StoredAuthSession?> load() async {
    final db = await _open();
    final rows = await db.query('auth_session');
    if (rows.isEmpty) return null;
    try {
      return StoredAuthSession.fromRow(rows.single);
    } on TypeError {
      await clear();
      return null;
    }
  }

  Future<void> save(StoredAuthSession session) async {
    final db = await _open();
    await db.insert('auth_session', session.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> clear() async {
    final db = await _open();
    await db.delete('auth_session');
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    await (await db)?.close();
  }
}
