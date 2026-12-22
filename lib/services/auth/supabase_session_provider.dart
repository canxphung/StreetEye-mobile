import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'api_session.dart';
import 'session_store.dart';

/// Current status of the Supabase guest/auth session for UI display.
enum AuthSessionStatus {
  unconfigured,
  initializing,
  ready,
  offline,
  needsReauth,
  error,
}

/// Manages a persistent Supabase Auth session using the documented Auth REST API:
/// - Anonymous sign-in: `POST /auth/v1/signup`
/// - Token refresh: `POST /auth/v1/token?grant_type=refresh_token`
/// - Sign out: `POST /auth/v1/logout`
///
/// The stored session survives app restarts in [SessionStore]. If a stored
/// session fails to refresh, we never silently sign up a new anonymous user
/// (which would orphan queued outbox items claimed by the original account).
class SupabaseSessionProvider extends ChangeNotifier implements SessionProvider {
  SupabaseSessionProvider({
    required String supabaseUrl,
    required String publishableKey,
    required this._store,
    http.Client? client,
    DateTime Function()? now,
    this.timeout = const Duration(seconds: 30),
  })  : _baseUrl = Uri.parse(supabaseUrl.endsWith('/') ? supabaseUrl : '$supabaseUrl/'),
        _apiKey = publishableKey,
        _client = client ?? http.Client(),
        _now = now ?? DateTime.now;

  final Uri _baseUrl;
  final String _apiKey;
  final SessionStore _store;
  final http.Client _client;
  final DateTime Function() _now;
  final Duration timeout;

  StoredAuthSession? _session;
  bool _loaded = false;
  bool _disposed = false;
  Future<ApiSession?>? _inFlight;
  AuthSessionStatus _status = AuthSessionStatus.initializing;
  Object? _lastError;

  AuthSessionStatus get status => _status;
  Object? get lastError => _lastError;
  String? get userId => _session?.userId;

  /// Restores the saved session from disk and creates a guest session only
  /// when no session has ever been stored.
  Future<ApiSession?> restoreOrSignIn() => current();

  @override
  Future<ApiSession?> current({bool refresh = false}) {
    if (_disposed) return Future.value(null);
    final running = _inFlight;
    if (running != null) return running;
    final run = _resolve(forceRefresh: refresh);
    _inFlight = run;
    return run.whenComplete(() => _inFlight = null);
  }

  Future<ApiSession?> _resolve({required bool forceRefresh}) async {
    if (!_loaded) {
      _session = await _loadQuietly();
      _loaded = true;
    }

    final existing = _session;
    if (existing != null && !forceRefresh && !existing.isExpiredAt(_now())) {
      _setState(AuthSessionStatus.ready, null);
      return ApiSession(userId: existing.userId, accessToken: existing.accessToken);
    }

    if (existing != null) {
      return _refreshSession(existing);
    }

    return _signInAnonymously();
  }

  Future<ApiSession?> _signInAnonymously() async {
    _setState(AuthSessionStatus.initializing, null);
    try {
      final response = await _client
          .post(
            _baseUrl.resolve('auth/v1/signup'),
            headers: _headers(),
            body: '{}',
          )
          .timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _setState(AuthSessionStatus.error, 'HTTP ${response.statusCode}');
        return null;
      }
      final session = _parseSession(response.body);
      if (session == null) {
        _setState(AuthSessionStatus.error, const FormatException('Missing Supabase session'));
        return null;
      }
      _session = session;
      await _store.save(session);
      _setState(AuthSessionStatus.ready, null);
      return ApiSession(userId: session.userId, accessToken: session.accessToken);
    } on Exception catch (e) {
      _setState(AuthSessionStatus.offline, e);
      return null;
    }
  }

  Future<ApiSession?> _refreshSession(StoredAuthSession existing) async {
    try {
      final response = await _client
          .post(
            _baseUrl.resolve('auth/v1/token?grant_type=refresh_token'),
            headers: _headers(),
            body: jsonEncode({'refresh_token': existing.refreshToken}),
          )
          .timeout(timeout);
      if (response.statusCode == 400 || response.statusCode == 401 || response.statusCode == 403) {
        // Keep userId awareness without silently switching accounts.
        _setState(AuthSessionStatus.needsReauth, 'HTTP ${response.statusCode}');
        return null;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        _setState(AuthSessionStatus.offline, 'HTTP ${response.statusCode}');
        return null;
      }
      final refreshed = _parseSession(response.body, fallbackUserId: existing.userId);
      if (refreshed == null) {
        _setState(AuthSessionStatus.error, const FormatException('Invalid refresh response'));
        return null;
      }
      if (refreshed.userId != existing.userId) {
        _setState(AuthSessionStatus.needsReauth, 'Account mismatch on refresh');
        return null;
      }
      _session = refreshed;
      await _store.save(refreshed);
      _setState(AuthSessionStatus.ready, null);
      return ApiSession(userId: refreshed.userId, accessToken: refreshed.accessToken);
    } on Exception catch (e) {
      _setState(AuthSessionStatus.offline, e);
      return null;
    }
  }

  /// Explicit reset requested by the user/tester when a session was revoked.
  Future<void> signOutAndClear() async {
    final existing = _session;
    if (existing != null) {
      try {
        await _client
            .post(
              _baseUrl.resolve('auth/v1/logout'),
              headers: {
                ..._headers(),
                'Authorization': 'Bearer ${existing.accessToken}',
              },
            )
            .timeout(const Duration(seconds: 10));
      } on Exception {
        // Local sign-out still succeeds when offline.
      }
    }
    _session = null;
    _loaded = true;
    await _store.clear();
    _setState(AuthSessionStatus.needsReauth, null);
  }

  Map<String, String> _headers() => {
        'Content-Type': 'application/json',
        'apikey': _apiKey,
      };

  StoredAuthSession? _parseSession(String body, {String? fallbackUserId}) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final accessToken = decoded['access_token'];
      final refreshToken = decoded['refresh_token'];
      if (accessToken is! String || accessToken.isEmpty) return null;
      if (refreshToken is! String || refreshToken.isEmpty) return null;

      String? userId;
      final user = decoded['user'];
      if (user is Map && user['id'] is String && (user['id'] as String).isNotEmpty) {
        userId = user['id'] as String;
      }
      userId ??= _jwtSub(accessToken) ?? fallbackUserId;
      if (userId == null || userId.isEmpty) return null;

      final expiresAtRaw = decoded['expires_at'];
      final expiresInRaw = decoded['expires_in'];
      DateTime? expiresAt;
      if (expiresAtRaw is num) {
        expiresAt = DateTime.fromMillisecondsSinceEpoch((expiresAtRaw * 1000).round(), isUtc: true);
      } else if (expiresInRaw is num) {
        expiresAt = _now().toUtc().add(Duration(seconds: expiresInRaw.round()));
      }

      return StoredAuthSession(
        userId: userId,
        accessToken: accessToken,
        refreshToken: refreshToken,
        expiresAt: expiresAt,
      );
    } on FormatException {
      return null;
    }
  }

  static String? _jwtSub(String token) {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      final sub = claims is Map ? claims['sub'] : null;
      return sub is String && sub.isNotEmpty ? sub : null;
    } on FormatException {
      return null;
    }
  }

  Future<StoredAuthSession?> _loadQuietly() async {
    try {
      return await _store.load();
    } on Exception catch (e) {
      debugPrint('Session store could not be read: $e');
      return null;
    }
  }

  void _setState(AuthSessionStatus status, Object? error) {
    if (_disposed) return;
    _status = status;
    _lastError = error;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _client.close();
    unawaited(_store.close());
    super.dispose();
  }
}
