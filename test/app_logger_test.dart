import 'package:flutter_test/flutter_test.dart';
import 'package:agrinova/core/services/app_logger.dart';

void main() {
  group('AppLogger Redaction Tests', () {
    final logger = AppLogger();

    setUp(() {
      logger.clearLogs();
    });

    test('redacts Bearer tokens, raw JWTs, and API keys', () {
      const jwt =
          'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U';
      const geminiKey = 'AIzaSyD1234567890abcdefghijkLMNOPQRSTU';
      const supabaseKey = 'sbp_0123456789abcdef0123456789abcdef012345';
      const midtransKey = 'Mid-server-ABCDEFGHIJKLMNOPQRSTUVWX';

      final sanitizedBearer = logger.sanitize('Authorization: Bearer $jwt');
      expect(sanitizedBearer, isNot(contains(jwt)));
      expect(sanitizedBearer, contains('[REDACTED_TOKEN]'));

      final sanitizedJwt = logger.sanitize('Token is $jwt');
      expect(sanitizedJwt, isNot(contains('eyJhbGciOi')));
      expect(sanitizedJwt, contains('[REDACTED_TOKEN]'));

      final sanitizedGemini = logger.sanitize('Failed with key $geminiKey');
      expect(sanitizedGemini, isNot(contains(geminiKey)));
      expect(sanitizedGemini, contains('[REDACTED_TOKEN]'));

      final sanitizedSupabase = logger.sanitize('Using $supabaseKey');
      expect(sanitizedSupabase, isNot(contains(supabaseKey)));
      expect(sanitizedSupabase, contains('[REDACTED_TOKEN]'));

      final sanitizedMidtrans = logger.sanitize('Midtrans: $midtransKey');
      expect(sanitizedMidtrans, isNot(contains(midtransKey)));
      expect(sanitizedMidtrans, contains('[REDACTED_TOKEN]'));
    });

    test('redacts secrets in URL query parameters', () {
      const url =
          'https://api.openweathermap.org/data/2.5/weather?lat=-6.2088&lon=106.8456&appid=secretOpenWeather123&api_key=anotherSecret456';
      final sanitized = logger.sanitize(url);

      expect(sanitized, isNot(contains('secretOpenWeather123')));
      expect(sanitized, isNot(contains('anotherSecret456')));
      expect(sanitized, contains('appid=[REDACTED]'));
      expect(sanitized, contains('[REDACTED_COORDS]'));
      expect(sanitized, contains('[REDACTED]'));
    });

    test('redacts email addresses', () {
      final sanitized = logger.sanitize(
        'Login failed for petani.hebat@agrinova.id and ab@test.co',
      );

      expect(sanitized, isNot(contains('petani.hebat@agrinova.id')));
      expect(sanitized, isNot(contains('ab@test.co')));
      expect(sanitized, contains('pe***@agrinova.id'));
      expect(sanitized, contains('***@test.co'));
    });

    test('redacts GPS coordinates in query strings and log messages', () {
      final sanitizedQuery = logger.sanitize(
        'Fetching https://api.example.com/weather?lat=-6.2088&lon=106.8456&units=metric',
      );
      expect(sanitizedQuery, isNot(contains('-6.2088')));
      expect(sanitizedQuery, isNot(contains('106.8456')));
      expect(sanitizedQuery, contains('[REDACTED_COORDS]'));

      final sanitizedKeyValue = logger.sanitize(
        'Location resolved: lat: -6.9175, lon: 107.6191',
      );
      expect(sanitizedKeyValue, isNot(contains('-6.9175')));
      expect(sanitizedKeyValue, isNot(contains('107.6191')));
      expect(sanitizedKeyValue, contains('[REDACTED_COORDS]'));
    });

    test('redacts sensitive data in error objects and stack traces', () {
      const secretJwt =
          'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJ1c2VyIjoiYnVkaSJ9.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c';
      final stack = StackTrace.fromString(
        '#0 fetch (user=farmer@agrinova.id&lat=-6.2088&lon=106.8456&token=$secretJwt)',
      );

      logger.error(
        'AuthTest',
        'Request failed for farmer@agrinova.id',
        Exception('Failed with token=$secretJwt at lat=-6.2088&lon=106.8456'),
        stack,
      );

      expect(logger.logs, hasLength(1));
      final entry = logger.logs.single;

      expect(entry.message, isNot(contains('farmer@agrinova.id')));
      expect(entry.message, contains('fa***@agrinova.id'));

      expect(entry.error, isNotNull);
      expect(entry.error, isNot(contains(secretJwt)));
      expect(entry.error, isNot(contains('-6.2088')));
      expect(entry.error, contains('[REDACTED_COORDS]'));

      expect(entry.stackTrace, isNotNull);
      expect(entry.stackTrace, isNot(contains('farmer@agrinova.id')));
      expect(entry.stackTrace, isNot(contains(secretJwt)));
      expect(entry.stackTrace, isNot(contains('-6.2088')));

      logger.clearLogs();
      expect(logger.logs, isEmpty);
    });
  });
}
