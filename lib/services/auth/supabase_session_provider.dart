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

/// Outcome of sending or verifying a 6-digit email OTP (A4–A10).
enum OtpErrorKind {
  invalidEmail,
  invalidCode,
  network,
  rateLimited,
  emailTaken,
  accountMismatch,
  server,
}

class OtpFlowException implements Exception {
  const OtpFlowException(this.kind, [this.message]);

  final OtpErrorKind kind;
  final String? message;

  @override
  String toString() => message ?? kind.name;
}

/// Flow mode for the OTP request: linking email into the existing guest user
/// preserves `auth.users.id` and `contributor_id` on the backend.
enum OtpFlowMode {
  linkGuest,
  signInEmail,
}

/// Manages a persistent Supabase Auth session using the documented Auth REST API:
/// - Anonymous sign-in: `POST /auth/v1/signup`
/// - Guest -> email linking: `PUT /auth/v1/user` + `POST /auth/v1/verify` (`type: email_change`)
/// - Existing email OTP sign-in: `POST /auth/v1/otp` + `POST /auth/v1/verify` (`type: email`)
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
  String? get email => _session?.email;
  bool get isAnonymous => _session?.isAnonymous ?? true;

  ApiSession _toApiSession(StoredAuthSession s) => ApiSession(
        userId: s.userId,
        accessToken: s.accessToken,
        email: s.email,
        isAnonymous: s.isAnonymous,
      );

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
      return _toApiSession(existing);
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
      return _toApiSession(session);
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
      return _toApiSession(refreshed);
    } on Exception catch (e) {
      _setState(AuthSessionStatus.offline, e);
      return null;
    }
  }

  /// Sends a 6-digit OTP to [email].
  ///
  /// When a live anonymous guest session exists, calls `PUT /auth/v1/user` so
  /// Supabase links [email] to the same `auth.users.id` (`contributor_id` stays
  /// unchanged). Otherwise calls `POST /auth/v1/otp` to sign in by email.
  Future<OtpFlowMode> sendEmailOtp(String rawEmail) async {
    final normalized = rawEmail.trim().toLowerCase();
    if (!_looksLikeEmail(normalized)) {
      throw const OtpFlowException(OtpErrorKind.invalidEmail, 'Email chưa đúng định dạng.');
    }
    if (!_loaded) {
      _session = await _loadQuietly();
      _loaded = true;
    }

    final existing = _session;
    final canLink = existing != null && existing.isAnonymous && !existing.isExpiredAt(_now());
    if (canLink) {
      try {
        final response = await _client
            .put(
              _baseUrl.resolve('auth/v1/user'),
              headers: {
                ..._headers(),
                'Authorization': 'Bearer ${existing.accessToken}',
              },
              body: jsonEncode({'email': normalized}),
            )
            .timeout(timeout);
        if (response.statusCode >= 200 && response.statusCode < 300) {
          return OtpFlowMode.linkGuest;
        }
        final code = _parseAuthError(response.body);
        if (response.statusCode == 429) {
          throw const OtpFlowException(OtpErrorKind.rateLimited);
        }
        if (response.statusCode == 422 ||
            code == 'email_exists' ||
            code == 'user_already_exists') {
          throw const OtpFlowException(OtpErrorKind.emailTaken);
        }
        if (response.statusCode == 401 || response.statusCode == 403) {
          // Guest session token expired; fall back to standard email OTP sign-in.
          return await _sendSignInOtp(normalized);
        }
        throw OtpFlowException(OtpErrorKind.server, 'HTTP ${response.statusCode}');
      } on OtpFlowException {
        rethrow;
      } on Exception {
        throw const OtpFlowException(OtpErrorKind.network);
      }
    }
    return _sendSignInOtp(normalized);
  }

  Future<OtpFlowMode> _sendSignInOtp(String email) async {
    try {
      final response = await _client
          .post(
            _baseUrl.resolve('auth/v1/otp'),
            headers: _headers(),
            body: jsonEncode({'email': email, 'create_user': true}),
          )
          .timeout(timeout);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return OtpFlowMode.signInEmail;
      }
      if (response.statusCode == 429) {
        throw const OtpFlowException(OtpErrorKind.rateLimited);
      }
      throw OtpFlowException(OtpErrorKind.server, 'HTTP ${response.statusCode}');
    } on OtpFlowException {
      rethrow;
    } on Exception {
      throw const OtpFlowException(OtpErrorKind.network);
    }
  }

  /// Verifies the 6-digit OTP sent by [sendEmailOtp] and saves the session.
  ///
  /// When [expectedOwnerId] is non-null and differs from the verified user ID
  /// returned by Supabase, throws [OtpFlowException(OtpErrorKind.accountMismatch)]
  /// so queued outbox items are never silently sent under another account.
  Future<ApiSession> verifyEmailOtp({
    required String rawEmail,
    required String rawCode,
    required OtpFlowMode mode,
    String? expectedOwnerId,
  }) async {
    final normalized = rawEmail.trim().toLowerCase();
    final code = rawCode.trim();
    if (code.length != 6 || int.tryParse(code) == null) {
      throw const OtpFlowException(OtpErrorKind.invalidCode, 'Nhập đủ 6 chữ số.');
    }

    final verifyType = mode == OtpFlowMode.linkGuest ? 'email_change' : 'email';
    http.Response response;
    try {
      response = await _client
          .post(
            _baseUrl.resolve('auth/v1/verify'),
            headers: _headers(),
            body: jsonEncode({
              'type': verifyType,
              'email': normalized,
              'token': code,
            }),
          )
          .timeout(timeout);
    } on Exception {
      throw const OtpFlowException(OtpErrorKind.network);
    }

    if (response.statusCode == 400 ||
        response.statusCode == 401 ||
        response.statusCode == 403 ||
        response.statusCode == 422) {
      throw const OtpFlowException(OtpErrorKind.invalidCode);
    }
    if (response.statusCode == 429) {
      throw const OtpFlowException(OtpErrorKind.rateLimited);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw OtpFlowException(OtpErrorKind.server, 'HTTP ${response.statusCode}');
    }

    final parsed = _parseSession(
      response.body,
      fallbackUserId: mode == OtpFlowMode.linkGuest ? _session?.userId : null,
      fallbackEmail: normalized,
      fallbackAnonymous: false,
    );
    if (parsed == null) {
      throw const OtpFlowException(OtpErrorKind.server, 'Missing verified session');
    }
    if (expectedOwnerId != null && parsed.userId != expectedOwnerId) {
      throw OtpFlowException(
        OtpErrorKind.accountMismatch,
        'Tài khoản này khác với tài khoản đã lưu báo cáo trước đó.',
      );
    }
    _session = parsed;
    _loaded = true;
    await _store.save(parsed);
    _setState(AuthSessionStatus.ready, null);
    return _toApiSession(parsed);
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

  static bool _looksLikeEmail(String value) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value);

  static String? _parseAuthError(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        if (decoded['error_code'] is String) return decoded['error_code'] as String;
        if (decoded['code'] is String) return decoded['code'] as String;
      }
    } on FormatException {
      // Ignore non-JSON bodies.
    }
    return null;
  }

  StoredAuthSession? _parseSession(
    String body, {
    String? fallbackUserId,
    String? fallbackEmail,
    bool? fallbackAnonymous,
  }) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final accessToken = decoded['access_token'];
      final refreshToken = decoded['refresh_token'];
      if (accessToken is! String || accessToken.isEmpty) return null;
      if (refreshToken is! String || refreshToken.isEmpty) return null;

      String? userId;
      String? email;
      bool? isAnon;
      final user = decoded['user'];
      if (user is Map) {
        if (user['id'] is String && (user['id'] as String).isNotEmpty) {
          userId = user['id'] as String;
        }
        if (user['email'] is String && (user['email'] as String).isNotEmpty) {
          email = user['email'] as String;
        }
        if (user['is_anonymous'] is bool) {
          isAnon = user['is_anonymous'] as bool;
        }
      }
      final claims = _jwtClaims(accessToken);
      userId ??= (claims?['sub'] is String && (claims!['sub'] as String).isNotEmpty
              ? claims['sub'] as String
              : null) ??
          fallbackUserId;
      if (userId == null || userId.isEmpty) return null;
      email ??= (claims?['email'] is String && (claims!['email'] as String).isNotEmpty
              ? claims['email'] as String
              : null) ??
          fallbackEmail;
      isAnon ??= (claims?['is_anonymous'] is bool ? claims!['is_anonymous'] as bool : null) ??
          fallbackAnonymous ??
          (email == null || email.isEmpty);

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
        email: email,
        isAnonymous: isAnon,
      );
    } on FormatException {
      return null;
    }
  }

  static Map<String, Object?>? _jwtClaims(String token) {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      return claims is Map ? claims.cast<String, Object?>() : null;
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
