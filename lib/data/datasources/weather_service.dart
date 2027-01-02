import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:agrinova/core/constants/env_config.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/pinned_http_client.dart';

class WeatherService {
  // Timeout duration for all requests
  static const Duration defaultTimeout = Duration(seconds: 15);

  final http.Client _httpClient;
  final bool _ownsClient;
  final Duration _timeout;
  final String? _apiKeyOverride;

  WeatherService({
    http.Client? httpClient,
    Duration? timeout,
    String? apiKey,
  })  : _timeout = timeout ?? defaultTimeout,
        _apiKeyOverride = apiKey,
        _ownsClient = httpClient == null,
        _httpClient = httpClient ??
            PinnedHttpClient(
              hostPins: EnvConfig.parseSslCertPins(),
              connectTimeout: timeout ?? defaultTimeout,
              requestTimeout: timeout ?? defaultTimeout,
            );

  String get apiKey => _apiKeyOverride ?? EnvConfig.openWeatherApiKey;

  Future<Map<String, dynamic>> fetchCurrentWeather(
      {required double lat, required double lon}) async {
    if (apiKey.isEmpty) {
      throw Exception('Layanan cuaca belum dikonfigurasi.');
    }

    final url = Uri.parse(
        'https://api.openweathermap.org/data/2.5/weather?lat=$lat&lon=$lon&appid=$apiKey&units=metric&lang=id');
    try {
      final response = await _httpClient.get(url).timeout(_timeout);

      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      }
      AppLogger().warning(
        'WeatherService',
        'Current weather request failed with status ${response.statusCode}',
      );
      throw Exception('Gagal memuat data cuaca saat ini.');
    } on TimeoutException catch (e) {
      AppLogger().warning('WeatherService', 'Current weather request timeout', e);
      throw TimeoutException('Permintaan data cuaca melebihi batas waktu.');
    } catch (e) {
      if (e is Exception &&
          e.toString().contains('Gagal memuat data cuaca saat ini.')) {
        rethrow;
      }
      AppLogger().warning('WeatherService', 'Current weather request failed', e);
      throw Exception('Gagal memuat data cuaca saat ini.');
    }
  }

  Future<Map<String, dynamic>> fetchForecast(
      {required double lat, required double lon}) async {
    if (apiKey.isEmpty) {
      throw Exception('Layanan cuaca belum dikonfigurasi.');
    }

    final url = Uri.parse(
        'https://api.openweathermap.org/data/2.5/forecast?lat=$lat&lon=$lon&appid=$apiKey&units=metric&lang=id');
    try {
      final response = await _httpClient.get(url).timeout(_timeout);

      if (response.statusCode == 200) {
        return json.decode(response.body) as Map<String, dynamic>;
      }
      AppLogger().warning(
        'WeatherService',
        'Forecast request failed with status ${response.statusCode}',
      );
      throw Exception('Gagal memuat prakiraan cuaca.');
    } on TimeoutException catch (e) {
      AppLogger().warning('WeatherService', 'Forecast request timeout', e);
      throw TimeoutException('Permintaan prakiraan cuaca melebihi batas waktu.');
    } catch (e) {
      if (e is Exception &&
          e.toString().contains('Gagal memuat prakiraan cuaca.')) {
        rethrow;
      }
      AppLogger().warning('WeatherService', 'Forecast request failed', e);
      throw Exception('Gagal memuat prakiraan cuaca.');
    }
  }

  void dispose() {
    if (_ownsClient) {
      _httpClient.close();
    }
  }
}
