import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:streeteye_test/services/auth/session_store.dart';
import 'package:streeteye_test/services/auth/supabase_session_provider.dart';
import '../../helpers/temp_database.dart';

String _fakeJwt(String sub) {
  String b64(Object v) => base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  return '${b64({'alg': 'ES256'})}.${b64({'sub': sub})}.sig';
}

void main() {
  late String dbPath;
  late DateTime now;

  setUp(() {
    dbPath = tempDatabasePath();
    now = DateTime.utc(2026, 12, 22, 10);
  });

  SessionStore openStore() => SessionStore(factory: databaseFactoryFfi, path: dbPath);

  test('Signs in anonymously once, persists across restarts, and restores', () async {
    var calls = 0;
    final p1 = SupabaseSessionProvider(
      supabaseUrl: 'https://proj.supabase.co',
      publishableKey: 'pub-key',
      store: openStore(),
      now: () => now,
      client: MockClient((req) async {
        calls++;
        expect(req.url.path, '/auth/v1/signup');
        expect(req.headers['apikey'], 'pub-key');
        return http.Response(
          jsonEncode({
            'access_token': _fakeJwt('anon-1'),
            'refresh_token': 'refresh-1',
            'expires_in': 3600,
            'user': {'id': 'anon-1'},
          }),
          200,
        );
      }),
    );
    addTearDown(p1.dispose);

    final results = await Future.wait([p1.current(), p1.current()]);
    expect(calls, 1);
    expect(results.first!.userId, 'anon-1');
    expect(results.last!.userId, 'anon-1');

    // Reopen provider on same SQLite file: should restore without HTTP call.
    var p2Calls = 0;
    final p2 = SupabaseSessionProvider(
      supabaseUrl: 'https://proj.supabase.co',
      publishableKey: 'pub-key',
      store: openStore(),
      now: () => now.add(const Duration(minutes: 10)),
      client: MockClient((_) async {
        p2Calls++;
        return http.Response('{}', 500);
      }),
    );
    addTearDown(p2.dispose);

    final restored = await p2.current();
    expect(p2Calls, 0);
    expect(restored!.userId, 'anon-1');
    expect(restored.accessToken, _fakeJwt('anon-1'));
  });

  test('Refreshes expired session and keeps original account when revoked', () async {
    var step = 0;
    final provider = SupabaseSessionProvider(
      supabaseUrl: 'https://proj.supabase.co',
      publishableKey: 'pub-key',
      store: openStore(),
      now: () => now,
      client: MockClient((req) async {
        step++;
        if (step == 1) {
          return http.Response(
            jsonEncode({
              'access_token': _fakeJwt('anon-1'),
              'refresh_token': 'refresh-1',
              'expires_in': 60,
            }),
            200,
          );
        }
        if (step == 2) {
          expect(req.url.path, '/auth/v1/token');
          expect(req.url.queryParameters['grant_type'], 'refresh_token');
          return http.Response(
            jsonEncode({
              'access_token': _fakeJwt('anon-1'),
              'refresh_token': 'refresh-2',
              'expires_in': 3600,
            }),
            200,
          );
        }
        return http.Response('{"error":"invalid_grant"}', 400);
      }),
    );
    addTearDown(provider.dispose);

    final first = await provider.current();
    expect(first!.userId, 'anon-1');

    now = now.add(const Duration(seconds: 45));
    final refreshed = await provider.current();
    expect(refreshed!.userId, 'anon-1');
    expect(provider.status, AuthSessionStatus.ready);

    // Revoked refresh must NOT silently create a different anonymous account.
    final revoked = await provider.current(refresh: true);
    expect(revoked, isNull);
    expect(provider.status, AuthSessionStatus.needsReauth);
    expect(provider.userId, 'anon-1');
  });

  test('Network error during refresh preserves saved session as offline', () async {
    var fail = false;
    final provider = SupabaseSessionProvider(
      supabaseUrl: 'https://proj.supabase.co',
      publishableKey: 'pub-key',
      store: openStore(),
      now: () => now,
      client: MockClient((_) async {
        if (fail) throw const SocketException('offline');
        return http.Response(
          jsonEncode({
            'access_token': _fakeJwt('anon-offline'),
            'refresh_token': 'r-1',
            'expires_in': 600,
          }),
          200,
        );
      }),
    );
    addTearDown(provider.dispose);

    expect((await provider.current())!.userId, 'anon-offline');
    fail = true;
    final afterFail = await provider.current(refresh: true);
    expect(afterFail, isNull);
    expect(provider.status, AuthSessionStatus.offline);
    expect(provider.userId, 'anon-offline');
  });
}
