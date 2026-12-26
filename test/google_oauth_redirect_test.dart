import 'package:flutter_test/flutter_test.dart';
import 'package:tabang/core/supabase/supabase_repository.dart';

void main() {
  group('TABANG Google OAuth redirect', () {
    test('local web development returns to localhost:5000', () {
      expect(
        tabangGoogleOAuthRedirect(
          isWeb: true,
          currentUri: Uri.parse('http://localhost:5000/login'),
        ),
        'http://localhost:5000/',
      );
    });

    test('127.0.0.1 local development normalizes to localhost:5000', () {
      expect(
        tabangGoogleOAuthRedirect(
          isWeb: true,
          currentUri: Uri.parse('http://127.0.0.1:5000/'),
        ),
        'http://localhost:5000/',
      );
    });

    test('Cloudflare Pages returns to the Pages deployment', () {
      expect(
        tabangGoogleOAuthRedirect(
          isWeb: true,
          currentUri: Uri.parse(
            'https://9ffeae78.tabang-wbackend.pages.dev/',
          ),
        ),
        'https://9ffeae78.tabang-wbackend.pages.dev/',
      );
    });

    test('other web deployments return to their own origin', () {
      expect(
        tabangGoogleOAuthRedirect(
          isWeb: true,
          currentUri: Uri.parse('https://tabang.example.com/auth/callback'),
        ),
        'https://tabang.example.com/',
      );
    });

    test('Android keeps its existing deep-link callback', () {
      expect(
        tabangGoogleOAuthRedirect(
          isWeb: false,
          currentUri: Uri.parse('https://9ffeae78.tabang-wbackend.pages.dev/'),
        ),
        'ph.edu.cjc.tabang://login-callback',
      );
    });
  });
}
