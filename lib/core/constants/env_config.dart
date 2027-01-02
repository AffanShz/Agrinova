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

  /// Validates that a non-empty URL parses cleanly as `https://<host>`.
  /// Empty strings are permitted so unit tests and offline/dev runs without
  /// `--dart-define` do not fail startup.
  static bool isValidHttpsUrl(String url) {
    if (url.isEmpty) return true;
    final uri = Uri.tryParse(url);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  /// Runtime check that all configured base URLs use HTTPS.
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
}
