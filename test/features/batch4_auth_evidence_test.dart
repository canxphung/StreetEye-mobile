import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:streeteye_test/services/auth/session_store.dart';
import 'package:streeteye_test/services/auth/supabase_session_provider.dart';
import 'package:streeteye_test/services/contributions/contribution.dart';
import 'package:streeteye_test/services/contributions/contribution_store.dart';
import '../helpers/temp_database.dart';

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
}
