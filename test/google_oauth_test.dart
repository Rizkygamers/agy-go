import 'package:flutter_test/flutter_test.dart';
import 'package:agy_go/google_oauth.dart';

void main() {
  test('GoogleOAuth.create builds a PKCE authorization URL', () {
    final oauth = GoogleOAuth.create();
    final uri = Uri.parse(oauth.authUrl);

    expect(uri.host, 'accounts.google.com');
    expect(uri.path, '/o/oauth2/auth');

    final q = uri.queryParameters;
    expect(q['client_id'], '1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com');
    expect(q['redirect_uri'], 'https://antigravity.google/oauth-callback');
    expect(q['response_type'], 'code');
    expect(q['access_type'], 'offline');
    expect(q['code_challenge_method'], 'S256');
    expect(q['code_challenge'], isNotEmpty);
    expect(q['state'], isNotEmpty);
    expect(q['scope'], contains('https://www.googleapis.com/auth/cloud-platform'));
    expect(q['scope'], contains('openid'));
  });

  test('GoogleOAuth.create is unique per call (fresh PKCE/state)', () {
    final a = GoogleOAuth.create();
    final b = GoogleOAuth.create();
    expect(a.authUrl, isNot(b.authUrl));
  });
}
