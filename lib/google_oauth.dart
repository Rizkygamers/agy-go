import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// In-app Google OAuth for Antigravity CLI.
///
/// `agy -p ...` never starts a login — its auth is only reachable from the
/// interactive TUI (which needs a PTY Android can't give it). So we replicate
/// the exact flow the TUI uses: PKCE + the hosted
/// `https://antigravity.google/oauth-callback` redirect (out-of-band), where the
/// user copies the authorization code shown on that page. The token is written
/// in agy's `antigravity-oauth-token` format, so agy then loads it directly.
class GoogleOAuth {
  static const _clientId =
      '1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com';
  // Public installed-app client secret embedded in agy (verified against
  // Google's token endpoint; not a confidential credential).
  static const _clientSecret = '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';
  static const _redirectUri = 'https://antigravity.google/oauth-callback';
  static const _authEndpoint = 'https://accounts.google.com/o/oauth2/auth';
  static const _tokenEndpoint = 'https://oauth2.googleapis.com/token';
  static const _scopes = <String>[
    'https://www.googleapis.com/auth/cloud-platform',
    'https://www.googleapis.com/auth/userinfo.email',
    'https://www.googleapis.com/auth/userinfo.profile',
    'https://www.googleapis.com/auth/cclog',
    'https://www.googleapis.com/auth/experimentsandconfigs',
    'https://www.googleapis.com/auth/aicode',
    'openid',
  ];

  GoogleOAuth._(this._codeVerifier, this.authUrl);

  final String _codeVerifier;

  /// The authorization URL to open in the browser.
  final String authUrl;

  factory GoogleOAuth.create() {
    final verifier = _random(64);
    final challenge =
        base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
    return GoogleOAuth._(verifier, '$_authEndpoint?${_form({
      'access_type': 'offline',
      'client_id': _clientId,
      'code_challenge': challenge,
      'code_challenge_method': 'S256',
      'prompt': 'consent',
      'redirect_uri': _redirectUri,
      'response_type': 'code',
      'scope': _scopes.join(' '),
      'state': _random(24),
    })}');
  }

  /// Exchanges the pasted [rawCode] for tokens and hands the agy-format token
  /// JSON to [onToken] for persistence. Returns the signed-in email (may be '').
  Future<String> exchange(
    String rawCode, {
    required Future<void> Function(String json) onToken,
  }) async {
    var code = rawCode.trim();
    if (code.startsWith('http')) {
      code = Uri.tryParse(code)?.queryParameters['code'] ?? code;
    }
    if (code.isEmpty) throw Exception('kode kosong');

    final client = HttpClient();
    try {
      final req = await client.postUrl(Uri.parse(_tokenEndpoint));
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded');
      req.write(_form({
        'client_id': _clientId,
        'client_secret': _clientSecret,
        'code': code,
        'code_verifier': _codeVerifier,
        'grant_type': 'authorization_code',
        'redirect_uri': _redirectUri,
      }));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final map = (jsonDecode(body) as Map).cast<String, dynamic>();
      if (res.statusCode != 200 || map['error'] != null) {
        throw Exception(map['error_description'] ?? map['error'] ?? 'HTTP ${res.statusCode}');
      }
      final access = map['access_token'] as String?;
      final refresh = map['refresh_token'] as String?;
      if (access == null || refresh == null) throw Exception('respons token tidak lengkap');

      final expiresIn = (map['expires_in'] as num?)?.toInt() ?? 3599;
      final email = _emailFromIdToken(map['id_token'] as String?) ?? '';
      final token = {
        'token': {
          'access_token': access,
          'token_type': (map['token_type'] as String?) ?? 'Bearer',
          'refresh_token': refresh,
          'expiry': DateTime.now().toUtc().add(Duration(seconds: expiresIn)).toIso8601String(),
          'expires_in': expiresIn,
        },
        'auth_method': 'consumer',
        'id_token_email': email,
      };
      await onToken(jsonEncode(token));
      return email;
    } finally {
      client.close(force: true);
    }
  }

  static String _form(Map<String, String> m) => m.entries
      .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
      .join('&');

  static String _random(int n) {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final r = Random.secure();
    return List.generate(n, (_) => chars[r.nextInt(chars.length)]).join();
  }

  static String? _emailFromIdToken(String? idToken) {
    if (idToken == null) return null;
    try {
      final parts = idToken.split('.');
      if (parts.length < 2) return null;
      final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      return (payload as Map)['email'] as String?;
    } catch (_) {
      return null;
    }
  }
}
