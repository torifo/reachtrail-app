import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose/jose.dart';
import 'package:reachtrail_api/src/server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const _secret = 'a-test-secret-that-is-at-least-32-chars';

void main() {
  late Directory tempDir;
  late ReachTrailUserStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('reachtrail-guard-test');
    store = ReachTrailUserStore('${tempDir.path}/users.json');
  });

  tearDown(() => tempDir.delete(recursive: true));

  Handler handlerWith({String yahooApiKey = '', int perUserDailyQuota = 1000}) {
    return buildHandler(
      ReachTrailApiConfig(
        port: 0,
        googleClientIds: const {'client-id'},
        sessionSecret: _secret,
        userStorePath: store.path,
        allowedOrigins: const {'http://localhost:3000'},
        yahooApiKey: yahooApiKey,
        yahooUserDailyQuota: perUserDailyQuota,
      ),
    );
  }

  Future<String> signedInToken(String sub) async {
    final user = await store.upsertGoogleUser(
      googleSub: sub,
      email: '$sub@example.com',
    );
    return SessionTokenIssuer(_secret).issue(user);
  }

  /// Runs [body] with stderr collected instead of printed.
  Future<String> captureStderr(Future<void> Function() body) async {
    final sink = _BufferSink();
    await IOOverrides.runZoned(body, stderr: () => sink);
    return sink.text;
  }

  test('keeps every account when many people sign in at once', () async {
    await Future.wait([
      for (var i = 0; i < 40; i++)
        store.upsertGoogleUser(googleSub: 'sub-$i', email: '$i@example.com'),
    ]);

    expect(await store.loadAll(), hasLength(40));
  });

  test('a sign-in during a deletion does not bring the account back', () async {
    final gone = await store.upsertGoogleUser(
      googleSub: 'gone',
      email: 'gone@example.com',
    );
    await Future.wait([
      store.upsertGoogleUser(googleSub: 'other', email: 'other@example.com'),
      store.deleteById(gone.id),
      store.upsertGoogleUser(googleSub: 'third', email: 'third@example.com'),
    ]);

    expect((await store.loadAll()).map((user) => user.googleSub), {
      'other',
      'third',
    });
  });

  group('session secret', () {
    test('refuses to start with a missing, sample or short value', () {
      for (final secret in [null, '', 'change-me', 'short-secret']) {
        expect(() => requireSessionSecret(secret), throwsStateError);
      }
      expect(requireSessionSecret(_secret), _secret);
    });
  });

  group('POST /auth/google', () {
    Request signIn(String body, {String ip = '203.0.113.1'}) => Request(
      'POST',
      Uri.parse('http://localhost/auth/google'),
      headers: {'x-real-ip': ip},
      body: body,
    );

    test('signs in with a token signed by Google', () async {
      final googleKey = JsonWebKey.generate('RS256');
      final idToken =
          (JsonWebSignatureBuilder()
                ..jsonContent = {
                  'iss': 'https://accounts.google.com',
                  'aud': 'client-id',
                  'sub': 'google-sub',
                  'email': 'user@example.com',
                  'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 600,
                }
                ..addRecipient(googleKey, algorithm: 'RS256'))
              .build()
              .toCompactSerialization();
      final handler = http.runWithClient(
        handlerWith,
        () => MockClient(
          (_) async => http.Response(
            jsonEncode({
              'keys': [googleKey.toJson()],
            }),
            200,
          ),
        ),
      );

      final response = await handler(signIn(jsonEncode({'idToken': idToken})));
      expect(response.statusCode, 200);
      final session = jsonDecode(await response.readAsString()) as Map;
      final me = await handler(
        Request(
          'GET',
          Uri.parse('http://localhost/me'),
          headers: {'authorization': 'Bearer ${session['sessionToken']}'},
        ),
      );
      expect(
        jsonDecode(await me.readAsString()),
        containsPair('email', 'user@example.com'),
      );
    });

    test('rejects a malformed token without logging it', () async {
      final handler = handlerWith();
      late Response response;
      final logged = await captureStderr(() async {
        response = await handler(signIn(jsonEncode({'idToken': 'x' * 2000})));
      });

      expect(response.statusCode, 401);
      expect(logged, isNot(contains('xxxx')));
    });

    test('rejects an oversized body', () async {
      final response = await handlerWith()(
        signIn(jsonEncode({'idToken': 'x' * 100000})),
      );

      expect(response.statusCode, 413);
    });

    test('answers 400 when the body is not an object', () async {
      final response = await handlerWith()(signIn('[]'));

      expect(response.statusCode, 400);
    });

    test('limits attempts per address', () async {
      final handler = handlerWith();
      final statuses = <int>[];
      for (var i = 0; i < 40; i++) {
        statuses.add((await handler(signIn('{}'))).statusCode);
      }

      expect(statuses.first, 400);
      expect(statuses.last, 429);
      expect((await handler(signIn('{}', ip: '203.0.113.2'))).statusCode, 400);
    });
  });

  group('/yahoo/localSearch', () {
    Future<Response> search(
      Handler handler,
      String token, {
      required MockClientHandler upstream,
      String method = 'POST',
    }) => http.runWithClient(
      () async => handler(
        Request(
          method,
          Uri.parse(
            'http://localhost/yahoo/localSearch'
            '${method == 'GET' ? '?query=soba&lat=35.1' : ''}',
          ),
          headers: {'authorization': 'Bearer $token'},
          body: method == 'POST' ? 'query=soba&lat=35.1&appid=other' : null,
        ),
      ),
      () => MockClient(upstream),
    );

    test('takes the conditions from the body or the query string', () async {
      final handler = handlerWith(yahooApiKey: 'server-key');
      final token = await signedInToken('sub');
      for (final method in ['POST', 'GET']) {
        late Uri upstreamUri;
        final response = await search(
          handler,
          token,
          method: method,
          upstream: (request) async {
            upstreamUri = request.url;
            return http.Response('{"Feature":[]}', 200);
          },
        );

        expect(response.statusCode, 200);
        expect(upstreamUri.queryParameters, {
          'query': 'soba',
          'lat': '35.1',
          'appid': 'server-key',
        });
      }
    });

    test(
      'keeps the key and the conditions out of the log on failure',
      () async {
        final handler = handlerWith(yahooApiKey: 'server-key');
        final token = await signedInToken('sub');
        late Response response;
        final logged = await captureStderr(() async {
          response = await search(
            handler,
            token,
            upstream: (request) async =>
                throw http.ClientException('Connection refused', request.url),
          );
        });

        expect(response.statusCode, 502);
        expect(logged, isNot(contains('server-key')));
        expect(logged, isNot(contains('35.1')));
      },
    );

    test('one account cannot spend the whole daily quota', () async {
      final handler = handlerWith(
        yahooApiKey: 'server-key',
        perUserDailyQuota: 2,
      );
      final greedy = await signedInToken('greedy');
      final other = await signedInToken('other');
      Future<int> call(String token) async => (await search(
        handler,
        token,
        upstream: (_) async => http.Response('{}', 200),
      )).statusCode;

      expect([await call(greedy), await call(greedy)], [200, 200]);
      expect(await call(greedy), 429);
      expect(await call(other), 200);
    });

    test('rejects the token of a deleted account', () async {
      final handler = handlerWith(yahooApiKey: 'server-key');
      final token = await signedInToken('sub');
      await store.deleteById((await store.loadAll()).single.id);

      final response = await search(
        handler,
        token,
        upstream: (_) async => http.Response('{}', 200),
      );

      expect(response.statusCode, 401);
    });
  });
}

class _BufferSink implements Stdout {
  final StringBuffer _buffer = StringBuffer();

  String get text => _buffer.toString();

  @override
  void writeln([Object? object = '']) => _buffer.writeln(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
