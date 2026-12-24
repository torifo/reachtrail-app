import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:reachtrail_app/services/browser_google_sign_in.dart';
import 'package:reachtrail_app/services/google_auth_service.dart';
import 'package:reachtrail_app/services/local_config_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _clientId = '123-abc.apps.googleusercontent.com';
const _redirect = 'com.googleusercontent.apps.123-abc:/oauth2redirect';

String _idToken(Map<String, Object?> claims) =>
    'h.${base64Url.encode(utf8.encode(jsonEncode(claims))).replaceAll('=', '')}.s';

class _ConfigService extends LocalConfigService {
  @override
  Future<LocalConfig> load() async => const LocalConfig(
    placeSearchProvider: 'mock',
    yahooApiKey: '',
    yahooProxyBaseUrl: '',
    apiBaseUrl: 'https://api.example.test',
    googleWebClientId: '',
    googleMacosClientId: _clientId,
    googleWindowsClientId: '',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Uri opened;

  /// Plays the browser: [answer] gets the page that was opened and returns the
  /// address Google would send the user back to, or null for a closed page.
  void browser(String? Function(Uri page) answer) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(BrowserGoogleSignIn.channel, (call) async {
          final arguments = (call.arguments as Map).cast<String, String>();
          expect(arguments['scheme'], _redirect.split(':').first);
          return answer(opened = Uri.parse(arguments['url']!));
        });
  }

  String signedIn(Uri page) =>
      '$_redirect?state=${page.queryParameters['state']}&code=the-code';

  test('trades the code for an identity, proving it asked for it', () async {
    browser(signedIn);
    late Map<String, String> sent;
    final identity = await BrowserGoogleSignIn(
      MockClient((request) async {
        expect('${request.url}', 'https://oauth2.googleapis.com/token');
        sent = request.bodyFields;
        return http.Response(
          jsonEncode({
            'id_token': _idToken({
              'sub': '42',
              'email': 'user@example.com',
              'name': '利用者',
            }),
          }),
          200,
        );
      }),
    ).authenticate(_clientId);

    expect(opened.host, 'accounts.google.com');
    expect(opened.queryParameters['redirect_uri'], _redirect);
    expect(sent['code'], 'the-code');
    expect(sent['redirect_uri'], _redirect);
    expect(
      opened.queryParameters['code_challenge'],
      base64Url
          .encode(sha256.convert(ascii.encode(sent['code_verifier']!)).bytes)
          .replaceAll('=', ''),
    );
    expect(identity!.id, '42');
    expect(identity.email, 'user@example.com');
    expect(identity.displayName, '利用者');
  });

  final neverCalled = MockClient((_) async => fail('no request expected'));

  test('refuses an answer to a question it did not ask', () async {
    browser((_) => '$_redirect?state=someone-else&code=the-code');
    await expectLater(
      BrowserGoogleSignIn(neverCalled).authenticate(_clientId),
      throwsFormatException,
    );
  });

  test('a closed page or a refusal is not a failure', () async {
    browser((_) => null);
    expect(
      await BrowserGoogleSignIn(neverCalled).authenticate(_clientId),
      null,
    );
    browser((_) => '$_redirect?error=access_denied');
    expect(
      await BrowserGoogleSignIn(neverCalled).authenticate(_clientId),
      null,
    );
  });

  group('on macOS', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    });
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    Future<GoogleAuthService> signIn(http.Client client) async {
      final service = GoogleAuthService(
        configService: _ConfigService(),
        httpClient: client,
      );
      addTearDown(service.dispose);
      // The plugin would throw here: nothing answers its channel in a test.
      await service.initialize();
      expect(service.errorMessage, isNull);
      expect(service.usedLightweightAuthentication, isFalse);
      await service.signIn();
      return service;
    }

    http.Response google(http.Request request) => http.Response(
      jsonEncode(
        request.url.host == 'oauth2.googleapis.com'
            ? {
                'id_token': _idToken({
                  'sub': '42',
                  'email': 'user@example.com',
                }),
              }
            : {
                'sessionToken': 'session-1',
                'user': {'id': '42', 'email': 'user@example.com'},
              },
      ),
      200,
    );

    test('signs in through the browser and out again', () async {
      browser(signedIn);
      final service = await signIn(MockClient((r) async => google(r)));
      expect(service.currentUser!.sessionToken, 'session-1');
      expect(service.isSigningIn, isFalse);

      await service.signOut(forgetAccount: true);
      expect(service.isSignedIn, isFalse);
      expect(service.errorMessage, isNull);
    });

    test('a closed page leaves the sign-in screen without an error', () async {
      browser((_) => null);
      final service = await signIn(neverCalled);
      expect(service.isSignedIn, isFalse);
      expect(service.isSigningIn, isFalse);
      expect(service.errorMessage, isNull);
    });

    test('an answer that cannot be used is said out loud', () async {
      browser(signedIn);
      final service = await signIn(
        MockClient(
          (_) async => http.Response('{"error":"invalid_grant"}', 400),
        ),
      );
      expect(service.isSignedIn, isFalse);
      expect(service.errorMessage, contains('Google ログインに失敗しました'));
    });
  });
}
