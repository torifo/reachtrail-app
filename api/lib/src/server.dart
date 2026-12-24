import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:jose/jose.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

class ReachTrailApiConfig {
  const ReachTrailApiConfig({
    required this.port,
    required this.googleClientIds,
    required this.sessionSecret,
    required this.userStorePath,
    required this.allowedOrigins,
    required this.yahooApiKey,
    this.yahooDailyQuota = 45000,
    this.yahooUserDailyQuota = 1000,
  });

  factory ReachTrailApiConfig.fromEnvironment() {
    final allowedOrigins =
        (Platform.environment['ALLOWED_ORIGINS'] ??
                'https://app.reachtrail.riumu.net,http://localhost:3000,http://localhost:8080')
            .split(',')
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toSet();
    final clientIds =
        (Platform.environment['GOOGLE_ALLOWED_CLIENT_IDS'] ??
                '823224608668-trbi6qgpsmsn2o8qika1bbf8o30ihqpd.apps.googleusercontent.com,823224608668-9blagvtvvuoa728q195ma5jlpeq1308a.apps.googleusercontent.com')
            .split(',')
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toSet();

    return ReachTrailApiConfig(
      port: int.tryParse(Platform.environment['PORT'] ?? '') ?? 8080,
      googleClientIds: clientIds,
      sessionSecret: requireSessionSecret(
        Platform.environment['SESSION_SECRET'],
      ),
      userStorePath:
          Platform.environment['USER_STORE_PATH'] ??
          './data/reachtrail-users.json',
      allowedOrigins: allowedOrigins,
      yahooApiKey: Platform.environment['YAHOO_API_KEY'] ?? '',
      // Yahoo! JAPAN caps one application id at 50,000 calls a day; stop a
      // little short so a burst never trips the upstream limit for everyone.
      yahooDailyQuota:
          int.tryParse(Platform.environment['YAHOO_DAILY_QUOTA'] ?? '') ??
          45000,
    );
  }

  final int port;
  final Set<String> googleClientIds;
  final String sessionSecret;
  final String userStorePath;
  final Set<String> allowedOrigins;
  final String yahooApiKey;

  /// Upstream calls allowed per calendar day (JST) across all users.
  final int yahooDailyQuota;

  /// Upstream calls one account may make in 24 hours, so that a single user
  /// cannot spend [yahooDailyQuota] for everyone.
  final int yahooUserDailyQuota;
}

/// Returns [value], or throws when it is missing or guessable: anyone who knows
/// the secret can sign a session token for any account.
String requireSessionSecret(String? value) {
  if (value == null || value.length < 32) {
    throw StateError(
      'SESSION_SECRET must be a random value of at least 32 characters.',
    );
  }
  return value;
}

class ReachTrailUser {
  const ReachTrailUser({
    required this.id,
    required this.googleSub,
    required this.email,
    this.displayName,
    this.avatarUrl,
    required this.createdAt,
    required this.lastLoginAt,
  });

  final String id;
  final String googleSub;
  final String email;
  final String? displayName;
  final String? avatarUrl;
  final DateTime createdAt;
  final DateTime lastLoginAt;

  ReachTrailUser copyWith({
    String? email,
    String? displayName,
    String? avatarUrl,
    DateTime? lastLoginAt,
  }) {
    return ReachTrailUser(
      id: id,
      googleSub: googleSub,
      email: email ?? this.email,
      displayName: displayName ?? this.displayName,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      createdAt: createdAt,
      lastLoginAt: lastLoginAt ?? this.lastLoginAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'googleSub': googleSub,
      'email': email,
      'displayName': displayName,
      'avatarUrl': avatarUrl,
      'createdAt': createdAt.toIso8601String(),
      'lastLoginAt': lastLoginAt.toIso8601String(),
    };
  }

  factory ReachTrailUser.fromJson(Map<String, dynamic> json) {
    return ReachTrailUser(
      id: '${json['id']}',
      googleSub: '${json['googleSub']}',
      email: '${json['email']}',
      displayName: json['displayName'] as String?,
      avatarUrl: json['avatarUrl'] as String?,
      createdAt: DateTime.parse('${json['createdAt']}'),
      lastLoginAt: DateTime.parse('${json['lastLoginAt']}'),
    );
  }
}

class ReachTrailUserStore {
  ReachTrailUserStore(this.path);

  final String path;
  Future<void> _lastWrite = Future.value();

  /// Runs one read-modify-write at a time; overlapping ones would overwrite
  /// each other's accounts.
  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _lastWrite.then((_) => action());
    _lastWrite = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<List<ReachTrailUser>> loadAll() async {
    final file = File(path);
    if (!await file.exists()) {
      return <ReachTrailUser>[];
    }
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) {
      return <ReachTrailUser>[];
    }
    final decoded = jsonDecode(raw) as List<dynamic>;
    return decoded
        .map((item) => ReachTrailUser.fromJson(Map<String, dynamic>.from(item)))
        .toList();
  }

  Future<ReachTrailUser> upsertGoogleUser({
    required String googleSub,
    required String email,
    String? displayName,
    String? avatarUrl,
  }) => _exclusive(() async {
    final users = await loadAll();
    final now = DateTime.now().toUtc();
    final index = users.indexWhere((user) => user.googleSub == googleSub);
    final updated = index >= 0
        ? users[index].copyWith(
            email: email,
            displayName: displayName,
            avatarUrl: avatarUrl,
            lastLoginAt: now,
          )
        : ReachTrailUser(
            id: _makeUserId(googleSub),
            googleSub: googleSub,
            email: email,
            displayName: displayName,
            avatarUrl: avatarUrl,
            createdAt: now,
            lastLoginAt: now,
          );

    if (index >= 0) {
      users[index] = updated;
    } else {
      users.add(updated);
    }

    await _writeAll(users);
    return updated;
  });

  /// Returns the user with [id], or null when no such user exists.
  Future<ReachTrailUser?> findById(String id) async {
    final users = await loadAll();
    for (final user in users) {
      if (user.id == id) {
        return user;
      }
    }
    return null;
  }

  /// Removes the user with [id]. Returns true when a user was actually deleted.
  Future<bool> deleteById(String id) => _exclusive(() async {
    final users = await loadAll();
    final remaining = users.where((user) => user.id != id).toList();
    if (remaining.length == users.length) {
      return false;
    }
    await _writeAll(remaining);
    return true;
  });

  Future<void> _writeAll(List<ReachTrailUser> users) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    // Renaming swaps the file in one step, so a reader never sees half of it.
    final next = File('$path.tmp');
    await next.writeAsString(
      const JsonEncoder.withIndent(
        '  ',
      ).convert(users.map((user) => user.toJson()).toList()),
      flush: true,
    );
    await next.rename(path);
  }

  String _makeUserId(String googleSub) {
    final digest = sha256.convert(utf8.encode(googleSub)).toString();
    return digest.substring(0, 24);
  }
}

class GoogleTokenVerifier {
  GoogleTokenVerifier({required this.allowedClientIds, http.Client? client})
    : _client = client ?? http.Client();

  static final Uri _jwksUri = Uri.parse(
    'https://www.googleapis.com/oauth2/v3/certs',
  );

  final Set<String> allowedClientIds;
  final http.Client _client;

  JsonWebKeyStore? _cachedKeyStore;
  DateTime? _cachedUntil;

  Future<Map<String, dynamic>> verifyIdToken(String idToken) async {
    await _refreshKeysIfNeeded();
    final keyStore = _cachedKeyStore;
    if (keyStore == null) {
      throw const AuthException('Google signing keys are unavailable.');
    }

    final JsonWebToken jwt;
    try {
      jwt = JsonWebToken.unverified(idToken);
    } catch (_) {
      throw const AuthException('Google ID token is malformed.');
    }
    final verified = await jwt.verify(keyStore, allowedArguments: ['RS256']);
    if (!verified) {
      throw const AuthException(
        'Google ID token signature verification failed.',
      );
    }

    final claims = jwt.claims;
    final violations = claims.validate();
    if (violations.isNotEmpty) {
      throw AuthException(violations.first.toString());
    }

    final issuer = claims.issuer?.toString();
    if (issuer != 'https://accounts.google.com' &&
        issuer != 'accounts.google.com') {
      throw const AuthException('Google ID token issuer is invalid.');
    }

    final audience = claims.audience ?? const [];
    if (!audience.any(allowedClientIds.contains)) {
      throw const AuthException('Google ID token audience is invalid.');
    }

    return claims.toJson();
  }

  Future<void> _refreshKeysIfNeeded() async {
    final now = DateTime.now().toUtc();
    if (_cachedKeyStore != null &&
        _cachedUntil != null &&
        now.isBefore(_cachedUntil!)) {
      return;
    }

    final response = await _client.get(_jwksUri);
    if (response.statusCode != 200) {
      throw AuthException(
        'Failed to fetch Google signing keys: ${response.statusCode}',
      );
    }

    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final keyStore = JsonWebKeyStore()
      ..addKeySet(JsonWebKeySet.fromJson(payload));
    _cachedKeyStore = keyStore;
    _cachedUntil = now.add(_readMaxAge(response.headers['cache-control']));
  }

  Duration _readMaxAge(String? cacheControl) {
    final match = RegExp(r'max-age=(\d+)').firstMatch(cacheControl ?? '');
    final seconds = int.tryParse(match?.group(1) ?? '') ?? 300;
    return Duration(seconds: seconds);
  }
}

class SessionTokenIssuer {
  SessionTokenIssuer(this.secret);

  final String secret;

  String issue(ReachTrailUser user) {
    final builder = JsonWebSignatureBuilder()
      ..jsonContent = {
        'sub': user.id,
        'email': user.email,
        'iat': DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000,
        'exp':
            DateTime.now()
                .toUtc()
                .add(const Duration(days: 7))
                .millisecondsSinceEpoch ~/
            1000,
      };

    builder.addRecipient(
      JsonWebKey.fromJson({
        'kty': 'oct',
        'k': base64UrlEncode(utf8.encode(secret)).replaceAll('=', ''),
      }),
      algorithm: 'HS256',
    );
    return builder.build().toCompactSerialization();
  }
}

/// Verifies the HS256 session tokens minted by [SessionTokenIssuer].
class SessionTokenVerifier {
  SessionTokenVerifier(this.secret);

  final String secret;

  /// Returns the token claims, or throws [AuthException] when the signature,
  /// structure, or expiry is not acceptable.
  Future<Map<String, dynamic>> verify(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      throw const AuthException('Session token is required.');
    }

    final JsonWebToken jwt;
    try {
      jwt = JsonWebToken.unverified(trimmed);
    } catch (_) {
      throw const AuthException('Session token is malformed.');
    }

    final keyStore = JsonWebKeyStore()..addKey(_key());
    final bool verified;
    try {
      // Pinning the algorithm keeps an attacker from downgrading to `none`.
      verified = await jwt.verify(keyStore, allowedArguments: ['HS256']);
    } catch (_) {
      throw const AuthException('Session token signature is invalid.');
    }
    if (!verified) {
      throw const AuthException('Session token signature is invalid.');
    }

    final claims = jwt.claims.toJson();

    final expiry = claims['exp'];
    if (expiry is! num) {
      throw const AuthException('Session token has no expiry.');
    }
    final expiresAt = DateTime.fromMillisecondsSinceEpoch(
      expiry.toInt() * 1000,
      isUtc: true,
    );
    if (!expiresAt.isAfter(DateTime.now().toUtc())) {
      throw const AuthException('Session token has expired.');
    }

    final subject = '${claims['sub'] ?? ''}';
    if (subject.isEmpty) {
      throw const AuthException('Session token has no subject.');
    }

    return claims;
  }

  JsonWebKey _key() {
    return JsonWebKey.fromJson({
      'kty': 'oct',
      'k': base64UrlEncode(utf8.encode(secret)).replaceAll('=', ''),
    });
  }
}

/// Fixed-window, in-memory request limiter keyed by user id or address.
///
/// The API runs as one process, so per-process counting is enough.
class RateLimiter {
  RateLimiter({
    this.maxRequests = 60,
    this.window = const Duration(minutes: 1),
  });

  final int maxRequests;
  final Duration window;
  final Map<String, _RateWindow> _windows = {};

  /// Returns true when the call is allowed, false when the caller is over quota.
  bool allow(String key, {DateTime? now}) {
    final at = (now ?? DateTime.now()).toUtc();
    _windows.removeWhere(
      (_, value) => at.difference(value.startedAt) >= window,
    );

    final current = _windows[key];
    if (current == null || at.difference(current.startedAt) >= window) {
      _windows[key] = _RateWindow(startedAt: at, count: 1);
      return true;
    }
    if (current.count >= maxRequests) {
      return false;
    }
    current.count++;
    return true;
  }
}

/// Counts upstream calls per calendar day so the shared Yahoo! JAPAN quota
/// is never exhausted by normal traffic. Days roll over at midnight JST, the
/// same boundary Yahoo uses for the application id.
class DailyQuota {
  DailyQuota({required this.limit});

  final int limit;
  String _day = '';
  int _count = 0;

  static String dayKeyFor(DateTime at) {
    final jst = at.toUtc().add(const Duration(hours: 9));
    return '${jst.year}-${jst.month}-${jst.day}';
  }

  int get used => _count;

  /// Reserves one call; returns false when the day's budget is spent.
  bool allow({DateTime? now}) {
    final key = dayKeyFor(now ?? DateTime.now());
    if (key != _day) {
      _day = key;
      _count = 0;
    }
    if (_count >= limit) {
      return false;
    }
    _count++;
    return true;
  }
}

class _RateWindow {
  _RateWindow({required this.startedAt, required this.count});

  final DateTime startedAt;
  int count;
}

class AuthException implements Exception {
  const AuthException(this.message);

  final String message;

  @override
  String toString() => message;
}

Handler buildHandler(ReachTrailApiConfig config) {
  final router = Router();
  final userStore = ReachTrailUserStore(config.userStorePath);
  final verifier = GoogleTokenVerifier(
    allowedClientIds: config.googleClientIds,
  );
  final sessionIssuer = SessionTokenIssuer(config.sessionSecret);
  final sessionVerifier = SessionTokenVerifier(config.sessionSecret);
  final signInLimiter = RateLimiter(maxRequests: 20);
  final rateLimiter = RateLimiter();
  final userDailyLimiter = RateLimiter(
    maxRequests: config.yahooUserDailyQuota,
    window: const Duration(days: 1),
  );
  final dailyQuota = DailyQuota(limit: config.yahooDailyQuota);

  /// Resolves the caller's user id from the bearer token, or null when the
  /// request is not authenticated.
  Future<String?> authenticate(Request request) async {
    final header = request.headers['authorization'] ?? '';
    if (!header.toLowerCase().startsWith('bearer ')) {
      return null;
    }
    try {
      final claims = await sessionVerifier.verify(header.substring(7));
      final subject = '${claims['sub'] ?? ''}';
      return subject.isEmpty ? null : subject;
    } on AuthException {
      return null;
    }
  }

  Future<Response> deleteMe(Request request) async {
    final userId = await authenticate(request);
    if (userId == null) {
      return _jsonResponse(401, {
        'error': 'A valid session token is required.',
      });
    }
    try {
      await userStore.deleteById(userId);
      // 204 whether or not a row existed: the account is gone either way.
      return Response(204);
    } catch (error) {
      _logFailure(request, error);
      return _jsonResponse(500, {'error': 'Internal server error.'});
    }
  }

  Future<Response> getMe(Request request) async {
    final userId = await authenticate(request);
    if (userId == null) {
      return _jsonResponse(401, {
        'error': 'A valid session token is required.',
      });
    }
    try {
      final user = await userStore.findById(userId);
      if (user == null) {
        return _jsonResponse(401, {
          'error': 'A valid session token is required.',
        });
      }
      return _jsonResponse(200, {
        'id': user.id,
        'email': user.email,
        'displayName': user.displayName,
        'photoUrl': user.avatarUrl,
      });
    } catch (error) {
      _logFailure(request, error);
      return _jsonResponse(500, {'error': 'Internal server error.'});
    }
  }

  router.get('/me', getMe);
  router.delete('/me', deleteMe);
  router.post('/me/delete', deleteMe);

  router.get('/health', (Request request) {
    return Response.ok(
      jsonEncode({'status': 'ok'}),
      headers: {'content-type': 'application/json'},
    );
  });

  router.post('/auth/google', (Request request) async {
    if (!signInLimiter.allow(_clientAddress(request))) {
      return _jsonResponse(429, {
        'error': 'Too many sign-in attempts. Please retry in a minute.',
      });
    }
    try {
      final body = await _readBody(request);
      if (body == null) {
        return _jsonResponse(413, {'error': 'Request body is too large.'});
      }
      final payload = jsonDecode(body);
      final idToken = payload is Map
          ? '${payload['idToken'] ?? ''}'.trim()
          : '';
      if (idToken.isEmpty) {
        return _jsonResponse(400, {'error': 'idToken is required.'});
      }

      final claims = await verifier.verifyIdToken(idToken);
      final googleSub = '${claims['sub'] ?? ''}';
      final email = '${claims['email'] ?? ''}';
      if (googleSub.isEmpty || email.isEmpty) {
        return _jsonResponse(401, {
          'error': 'Google token payload is incomplete.',
        });
      }

      final user = await userStore.upsertGoogleUser(
        googleSub: googleSub,
        email: email,
        displayName: claims['name'] as String?,
        avatarUrl: claims['picture'] as String?,
      );
      final sessionToken = sessionIssuer.issue(user);

      return _jsonResponse(200, {
        'sessionToken': sessionToken,
        'user': user.toJson(),
      });
    } on AuthException catch (error) {
      return _jsonResponse(401, {'error': error.message});
    } on FormatException {
      return _jsonResponse(400, {'error': 'Request body must be valid JSON.'});
    } catch (error) {
      _logFailure(request, error);
      return _jsonResponse(500, {'error': 'Internal server error.'});
    }
  });

  Future<Response> localSearch(Request request) async {
    try {
      // The proxy spends our upstream quota, so it must never be open: require
      // a valid session and cap how fast any one account can use it.
      final userId = await authenticate(request);
      if (userId == null || await userStore.findById(userId) == null) {
        return _jsonResponse(401, {
          'error': 'A valid session token is required.',
        });
      }
      if (!rateLimiter.allow(userId)) {
        return _jsonResponse(429, {
          'error': 'Too many search requests. Please retry in a minute.',
          'reason': 'user_rate_limit',
        });
      }
      if (!userDailyLimiter.allow(userId)) {
        return _jsonResponse(429, {
          'error': 'Your search quota is exhausted. Please retry tomorrow.',
          'reason': 'user_daily_quota',
        });
      }
      if (!dailyQuota.allow()) {
        return _jsonResponse(429, {
          'error':
              'The daily search quota is exhausted. Please retry tomorrow.',
          'reason': 'daily_quota',
        });
      }

      if (config.yahooApiKey.isEmpty) {
        return _jsonResponse(500, {
          'error': 'YAHOO_API_KEY is not configured.',
        });
      }

      final body = await _readBody(request);
      if (body == null) {
        return _jsonResponse(413, {'error': 'Request body is too large.'});
      }
      final yahooUri =
          Uri.https('map.yahooapis.jp', '/search/local/V1/localSearch', {
            ...request.url.queryParameters,
            ...Uri.splitQueryString(body),
            'appid': config.yahooApiKey,
          });
      final response = await http
          .get(yahooUri)
          .timeout(const Duration(seconds: 15));
      return Response(
        response.statusCode,
        body: response.body,
        headers: {'content-type': 'application/json'},
      );
    } catch (error) {
      // Left uncaught, shelf would print the whole URL and the error, which
      // hold the search conditions and the Yahoo! key.
      _logFailure(request, error);
      return _jsonResponse(502, {'error': 'Search is unavailable right now.'});
    }
  }

  // The app posts the conditions so that they stay out of the reverse proxy's
  // access log; versions up to 1.0.0+10 still send them in the query string.
  router.post('/yahoo/localSearch', localSearch);
  router.get('/yahoo/localSearch', localSearch);

  final pipeline = const Pipeline()
      .addMiddleware(_logPathOnly())
      .addMiddleware(_cors(config.allowedOrigins));

  return pipeline.addHandler(router.call);
}

Middleware _cors(Set<String> allowedOrigins) {
  return (innerHandler) {
    return (request) async {
      final origin = request.headers['origin'];
      final allowOrigin = origin != null && allowedOrigins.contains(origin)
          ? origin
          : allowedOrigins.first;

      if (request.method == 'OPTIONS') {
        return Response.ok(
          '',
          headers: {
            'access-control-allow-origin': allowOrigin,
            'access-control-allow-methods': 'GET, POST, DELETE, OPTIONS',
            'access-control-allow-headers': 'content-type, authorization',
            'access-control-allow-credentials': 'true',
          },
        );
      }

      final response = await innerHandler(request);
      return response.change(
        headers: {
          ...response.headers,
          'access-control-allow-origin': allowOrigin,
          'access-control-allow-methods': 'GET, POST, DELETE, OPTIONS',
          'access-control-allow-headers': 'content-type, authorization',
          'access-control-allow-credentials': 'true',
        },
      );
    };
  };
}

/// Reads the body, or returns null once it passes 16 KB. A Google ID token is
/// under 2 KB, and verifying a huge one would hold up every other request.
Future<String?> _readBody(Request request) async {
  final bytes = <int>[];
  await for (final chunk in request.read()) {
    bytes.addAll(chunk);
    if (bytes.length > 16 * 1024) {
      return null;
    }
  }
  return utf8.decode(bytes);
}

/// The caller's address as set by the reverse proxy, which overwrites whatever
/// the client sent. `x-forwarded-for` starts with client-supplied values.
String _clientAddress(Request request) =>
    request.headers['x-real-ip'] ?? 'direct';

/// Logs the kind of failure only: messages can carry the token, the search
/// conditions or the Yahoo! key.
void _logFailure(Request request, Object error) {
  stderr.writeln(
    '${request.method} /${request.url.path} failed: ${error.runtimeType}',
  );
}

Response _jsonResponse(int statusCode, Map<String, dynamic> body) {
  return Response(
    statusCode,
    body: jsonEncode(body),
    headers: {'content-type': 'application/json'},
  );
}

Future<HttpServer> runServer(ReachTrailApiConfig config) {
  return shelf_io.serve(
    buildHandler(config),
    InternetAddress.anyIPv4,
    config.port,
    poweredByHeader: null,
  );
}

/// Access log that records method, path, status and duration only.
///
/// The default [logRequests] middleware prints the full request URL, which for
/// the search proxy contains the user's query and base-location coordinates.
/// The privacy policy promises the proxy does not retain search content, so
/// the query string is deliberately left out.
Middleware _logPathOnly() {
  return (Handler inner) {
    return (Request request) async {
      final started = DateTime.now();
      final response = await inner(request);
      final elapsed = DateTime.now().difference(started).inMilliseconds;
      stdout.writeln(
        '${started.toIso8601String()} ${request.method} '
        '/${request.url.path} ${response.statusCode} ${elapsed}ms',
      );
      return response;
    };
  };
}
