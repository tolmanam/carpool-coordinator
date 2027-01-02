import 'package:carpool_coordinator/services/sso_redirect_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UriSsoRedirectHelper', () {
    test('buildRedirectUrl returns configured URI string', () {
      final webHelper = UriSsoRedirectHelper(
        Uri.parse('https://example.org/carpool/'),
      );
      expect(webHelper.buildRedirectUrl(), 'https://example.org/carpool/');

      final appLinkHelper = UriSsoRedirectHelper(
        Uri.parse('https://app.example.org/sso/callback'),
      );
      expect(
        appLinkHelper.buildRedirectUrl(),
        'https://app.example.org/sso/callback',
      );
    });

    test('extractLoginToken extracts non-empty loginToken query param', () {
      final helper = UriSsoRedirectHelper(
        Uri.parse('https://example.org/carpool/'),
      );

      expect(
        helper.extractLoginToken(
          Uri.parse('https://example.org/carpool/?loginToken=tok_123'),
        ),
        'tok_123',
      );
      expect(
        helper.extractLoginToken(
          Uri.parse('https://example.org/carpool/?loginToken=%20tok_456%20'),
        ),
        'tok_456',
      );
    });

    test('extractLoginToken returns null when missing or blank', () {
      final helper = UriSsoRedirectHelper(
        Uri.parse('https://example.org/carpool/'),
      );

      expect(
        helper.extractLoginToken(Uri.parse('https://example.org/carpool/')),
        isNull,
      );
      expect(
        helper.extractLoginToken(
          Uri.parse('https://example.org/carpool/?loginToken='),
        ),
        isNull,
      );
      expect(
        helper.extractLoginToken(
          Uri.parse('https://example.org/carpool/?loginToken=%20%20'),
        ),
        isNull,
      );
    });
  });
}
