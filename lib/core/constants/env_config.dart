class EnvConfig {
  static String get modelTomatoUrl =>
      const String.fromEnvironment('MODEL_TOMATO');
  static String get modelPlantUrl =>
      const String.fromEnvironment('MODEL_PLANT');
  static String get modelRiceUrl =>
      const String.fromEnvironment('MODEL_RICE');
  static String get modelTeaUrl =>
      const String.fromEnvironment('MODEL_TEA');

  static String get supabaseUrl =>
      const String.fromEnvironment('SUPABASE_URL');
  static String get supabaseAnonKey =>
      const String.fromEnvironment('SUPABASE_ANON_KEY');

  static String get openWeatherApiKey =>
      const String.fromEnvironment('OPENWEATHER_API_KEY');
  static String get geminiApiKey =>
      const String.fromEnvironment('GEMINI_API_KEY');

  static String get midtransClientKey =>
      const String.fromEnvironment('MIDTRANS_CLIENT_KEY');

  /// Comma-separated host=pin1|pin2 SHA-256 certificate fingerprints (hex).
  /// Example: `xyz.supabase.co=ab12...|cd34...,api.openweathermap.org=ef56...`
  static String get sslCertPins =>
      const String.fromEnvironment('SSL_CERT_PINS');

  /// Expected lowercase SHA-256 hex fingerprint of the release APK signing cert.
  static String get androidSigningCertSha256 =>
      const String.fromEnvironment('ANDROID_SIGNING_CERT_SHA256');

  /// Validates that a non-empty URL parses cleanly as `https://<host>`.
  /// Empty strings are permitted so unit tests and offline/dev runs without
  /// `--dart-define` do not fail startup.
  static bool isValidHttpsUrl(String url) {
    if (url.isEmpty) return true;
    final uri = Uri.tryParse(url);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  /// Runtime check that all configured base URLs use HTTPS (MASVS-NETWORK-1).
  static bool validateHttpsUrls([List<String>? overrideUrls]) {
    final urls = overrideUrls ??
        [
          modelTomatoUrl,
          modelPlantUrl,
          modelRiceUrl,
          modelTeaUrl,
          supabaseUrl,
        ];
    for (final url in urls) {
      if (!isValidHttpsUrl(url)) {
        return false;
      }
    }
    return true;
  }

  /// Parses `host1=pinA|pinB,host2=pinC` into normalized lowercase SHA-256 sets.
  static Map<String, Set<String>> parseSslCertPins([String? rawPins]) {
    final raw = (rawPins ?? sslCertPins).trim();
    if (raw.isEmpty) return const {};

    final result = <String, Set<String>>{};
    for (final entry in raw.split(',')) {
      final trimmed = entry.trim();
      if (trimmed.isEmpty) continue;
      final eqIndex = trimmed.indexOf('=');
      if (eqIndex <= 0 || eqIndex >= trimmed.length - 1) continue;

      final host = trimmed.substring(0, eqIndex).trim().toLowerCase();
      final pinsRaw = trimmed.substring(eqIndex + 1).split('|');
      final pins = pinsRaw
          .map((p) => p.replaceAll(':', '').trim().toLowerCase())
          .where((p) => p.isNotEmpty)
          .toSet();
      if (host.isNotEmpty && pins.isNotEmpty) {
        result[host] = pins;
      }
    }
    return result;
  }
}
