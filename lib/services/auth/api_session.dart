import 'dart:convert';

/// The signed-in Supabase user, as needed to call write endpoints.
class ApiSession {
  const ApiSession({
    required this.userId,
    required this.accessToken,
    this.email,
    this.isAnonymous = false,
  });

  final String userId;
  final String accessToken;
  final String? email;
  final bool isAnonymous;
}

/// Supplies the current session. The real one should wrap Supabase Auth
/// (anonymous sign-in is enough); it is not built yet.
abstract interface class SessionProvider {
  /// Null when nobody is signed in. With [refresh], get a new access token
  /// because the server rejected the current one.
  Future<ApiSession?> current({bool refresh = false});
}

class NoSessionProvider implements SessionProvider {
  const NoSessionProvider();

  @override
  Future<ApiSession?> current({bool refresh = false}) async => null;
}

/// Debug only: a token pasted at build time with
/// --dart-define=STREETEYE_ACCESS_TOKEN=... It expires and is never refreshed.
class FixedTokenSessionProvider implements SessionProvider {
  const FixedTokenSessionProvider(this._session);

  final ApiSession _session;

  /// Reads the user id from the token's `sub` claim. Null if it is not a JWT.
  static FixedTokenSessionProvider? fromJwt(String token) {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      final sub = claims is Map ? claims['sub'] : null;
      if (sub is! String || sub.isEmpty) return null;
      return FixedTokenSessionProvider(ApiSession(userId: sub, accessToken: token));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<ApiSession?> current({bool refresh = false}) async => _session;
}
