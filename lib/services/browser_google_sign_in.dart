import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class GoogleIdentity {
  const GoogleIdentity({
    required this.idToken,
    required this.id,
    required this.email,
    this.displayName,
    this.photoUrl,
  });

  final String idToken;
  final String id;
  final String email;
  final String? displayName;
  final String? photoUrl;
}

/// Google sign-in through the user's browser, for macOS.
///
/// The google_sign_in plugin needs a keychain group there, which macOS grants
/// only to an app carrying a provisioning profile. Ours named a single Mac and
/// lasted seven days, so the downloaded app was killed at launch.
class BrowserGoogleSignIn {
  BrowserGoogleSignIn(this._httpClient);

  static const channel = MethodChannel('net.riumu.reachtrail/web_auth');

  final http.Client _httpClient;

  /// Returns null when the user closes the page or declines.
  Future<GoogleIdentity?> authenticate(String clientId) async {
    // Google sends installed apps back to their client id, reversed.
    final scheme = clientId.split('.').reversed.join('.');
    final redirectUri = '$scheme:/oauth2redirect';
    final verifier = _randomToken();
    final state = _randomToken();
    final challenge = sha256.convert(ascii.encode(verifier)).bytes;

    final returned = await channel.invokeMethod<String>('authenticate', {
      'scheme': scheme,
      'url': Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': clientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': 'openid email profile',
        'state': state,
        'code_challenge': _base64Url(challenge),
        'code_challenge_method': 'S256',
        // The browser remembers the last account; switching needs the chooser.
        'prompt': 'select_account',
      }).toString(),
    });
    if (returned == null) {
      return null;
    }
    final answer = Uri.parse(returned).queryParameters;
    if (answer['error'] == 'access_denied') {
      return null;
    }
    final code = answer['code'];
    if (code == null || answer['state'] != state) {
      throw const FormatException('Unexpected answer from Google sign-in.');
    }

    final response = await _httpClient
        .post(
          Uri.https('oauth2.googleapis.com', '/token'),
          body: {
            'client_id': clientId,
            'code': code,
            'code_verifier': verifier,
            'grant_type': 'authorization_code',
            'redirect_uri': redirectUri,
          },
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw http.ClientException('Google token HTTP ${response.statusCode}');
    }
    final idToken = (jsonDecode(response.body) as Map)['id_token'] as String;
    // Read, not verified: it came straight from Google, and our API checks the
    // signature before it opens a session.
    final claims =
        jsonDecode(
              utf8.decode(
                base64Url.decode(base64Url.normalize(idToken.split('.')[1])),
              ),
            )
            as Map<String, dynamic>;
    return GoogleIdentity(
      idToken: idToken,
      id: claims['sub'] as String,
      email: claims['email'] as String,
      displayName: claims['name'] as String?,
      photoUrl: claims['picture'] as String?,
    );
  }

  static String _randomToken() {
    final random = Random.secure();
    return _base64Url(List.generate(32, (_) => random.nextInt(256)));
  }

  static String _base64Url(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}
