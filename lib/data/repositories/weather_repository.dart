import 'package:agrinova/data/datasources/weather_service.dart';
import 'package:agrinova/data/datasources/location_service.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/core/services/app_logger.dart';

/// Sumber data cuaca untuk membedakan data live API, cache offline, atau tidak tersedia
enum WeatherDataSource {
  live,
  cached,
  unavailable,
}

/// Hasil fetch satu endpoint cuaca beserta asal data dan waktu pengambilan
class WeatherResult<T> {
  final T data;
  final WeatherDataSource source;
  final DateTime? fetchedAt;

  const WeatherResult({
    required this.data,
    required this.source,
    this.fetchedAt,
  });
}

/// Hasil gabungan fetch paralel cuaca saat ini, prakiraan, dan lokasi detail
class WeatherBundle {
  final Map<String, dynamic>? currentWeather;
  final List<dynamic> forecastList;
  final String? detailedLocation;
  final String? shortLocation;
  final WeatherDataSource currentSource;
  final WeatherDataSource forecastSource;
  final DateTime? fetchedAt;

  const WeatherBundle({
    required this.currentWeather,
    required this.forecastList,
    required this.currentSource,
    required this.forecastSource,
    this.fetchedAt,
    this.detailedLocation,
    this.shortLocation,
  });
}

/// Repository untuk mengelola data Cuaca
/// Abstraksi antara BLoC dan datasource (API/Cache)
class WeatherRepository {
  final WeatherService _weatherService;
  final LocationService _locationService;
  final CacheService _cacheService;

  WeatherRepository({
    required WeatherService weatherService,
    required LocationService locationService,
    required CacheService cacheService,
  })  : _weatherService = weatherService,
        _locationService = locationService,
        _cacheService = cacheService;

  /// Fetch cuaca saat ini dengan metadata asal data (live / cached / unavailable)
  Future<WeatherResult<Map<String, dynamic>?>> fetchCurrentWeather({
    double? lat,
    double? lon,
  }) async {
    final offlineMode = _cacheService.getOfflineMode();
    final cachedWeather = _cacheService.getCachedCurrentWeather();
    final cacheTime = _cacheService.getWeatherCacheTime();

    if (offlineMode) {
      if (cachedWeather != null) {
        AppLogger().debug('WeatherRepository', 'Offline mode, returning cached weather');
        return WeatherResult<Map<String, dynamic>?>(
          data: cachedWeather,
          source: WeatherDataSource.cached,
          fetchedAt: cacheTime,
        );
      }
      AppLogger().debug('WeatherRepository', 'Offline mode and weather cache is empty');
      return const WeatherResult<Map<String, dynamic>?>(
        data: null,
        source: WeatherDataSource.unavailable,
        fetchedAt: null,
      );
    }

    // Resolve coordinates: provided -> cache
    final cachedCoords = _cacheService.getCachedCoordinates();
    final resolvedLat = lat ?? cachedCoords?['latitude'];
    final resolvedLon = lon ?? cachedCoords?['longitude'];

    if (resolvedLat == null || resolvedLon == null) {
      if (cachedWeather != null) {
        return WeatherResult<Map<String, dynamic>?>(
          data: cachedWeather,
          source: WeatherDataSource.cached,
          fetchedAt: cacheTime,
        );
      }
      AppLogger().debug('WeatherRepository', 'No GPS or cached coordinates available');
      return const WeatherResult<Map<String, dynamic>?>(
        data: null,
        source: WeatherDataSource.unavailable,
        fetchedAt: null,
      );
    }

    // Fetch dari API
    try {
      final weather = await _weatherService.fetchCurrentWeather(
        lat: resolvedLat,
        lon: resolvedLon,
      );
      return WeatherResult<Map<String, dynamic>?>(
        data: weather,
        source: WeatherDataSource.live,
        fetchedAt: DateTime.now(),
      );
    } catch (e) {
      AppLogger().warning('WeatherRepository', 'API error', e);

      // Fallback ke cache jika API gagal
      if (cachedWeather != null) {
        return WeatherResult<Map<String, dynamic>?>(
          data: cachedWeather,
          source: WeatherDataSource.cached,
          fetchedAt: cacheTime,
        );
      }

      return const WeatherResult<Map<String, dynamic>?>(
        data: null,
        source: WeatherDataSource.unavailable,
        fetchedAt: null,
      );
    }
  }

  /// Fetch forecast cuaca dengan metadata asal data (live / cached / unavailable)
  Future<WeatherResult<List<dynamic>>> fetchForecast({
    double? lat,
    double? lon,
  }) async {
    final offlineMode = _cacheService.getOfflineMode();
    final cachedForecast = _cacheService.getCachedForecast();
    final cacheTime = _cacheService.getWeatherCacheTime();

    if (offlineMode) {
      if (cachedForecast != null) {
        AppLogger().debug('WeatherRepository', 'Offline mode, returning cached forecast');
        return WeatherResult<List<dynamic>>(
          data: cachedForecast,
          source: WeatherDataSource.cached,
          fetchedAt: cacheTime,
        );
      }
      AppLogger().debug('WeatherRepository', 'Offline mode and forecast cache is empty');
      return const WeatherResult<List<dynamic>>(
        data: [],
        source: WeatherDataSource.unavailable,
        fetchedAt: null,
      );
    }

    // Resolve coordinates: provided -> cache
    final cachedCoords = _cacheService.getCachedCoordinates();
    final resolvedLat = lat ?? cachedCoords?['latitude'];
    final resolvedLon = lon ?? cachedCoords?['longitude'];

    if (resolvedLat == null || resolvedLon == null) {
      if (cachedForecast != null) {
        return WeatherResult<List<dynamic>>(
          data: cachedForecast,
          source: WeatherDataSource.cached,
          fetchedAt: cacheTime,
        );
      }
      AppLogger().debug('WeatherRepository', 'No GPS or cached coordinates available for forecast');
      return const WeatherResult<List<dynamic>>(
        data: [],
        source: WeatherDataSource.unavailable,
        fetchedAt: null,
      );
    }

    // Fetch dari API
    try {
      final forecast = await _weatherService.fetchForecast(
        lat: resolvedLat,
        lon: resolvedLon,
      );
      return WeatherResult<List<dynamic>>(
        data: forecast['list'] ?? [],
        source: WeatherDataSource.live,
        fetchedAt: DateTime.now(),
      );
    } catch (e) {
      AppLogger().warning('WeatherRepository', 'API error', e);

      // Fallback ke cache jika API gagal
      if (cachedForecast != null) {
        return WeatherResult<List<dynamic>>(
          data: cachedForecast,
          source: WeatherDataSource.cached,
          fetchedAt: cacheTime,
        );
      }

      return const WeatherResult<List<dynamic>>(
        data: [],
        source: WeatherDataSource.unavailable,
        fetchedAt: null,
      );
    }
  }

  /// Fetch lokasi detail
  /// Menganggap string kosong dari geocoding sebagai kegagalan dan fallback ke cache (atau null jika cache kosong).
  Future<Map<String, String?>> fetchDetailedLocation(double lat, double lon) async {
    try {
      final locationData = await _locationService.getDetailedLocation(lat, lon);
      final locationStr = locationData['full']?.trim();
      final shortStr = locationData['short']?.trim();

      if (locationStr == null ||
          locationStr.isEmpty ||
          shortStr == null ||
          shortStr.isEmpty) {
        throw StateError('Empty geocoding result');
      }

      // Save ke cache
      await _cacheService.saveLocationData(
        locationStr,
        shortStr,
        lat,
        lon,
      );

      return {
        'full': locationStr,
        'short': shortStr,
      };
    } catch (e) {
      AppLogger().warning('WeatherRepository', 'Location error', e);
      final cachedFull = _cacheService.getCachedDetailedLocation();
      final cachedShort = _cacheService.getCachedShortLocation();
      final normalizedFull =
          (cachedFull != null && cachedFull.trim().isNotEmpty) ? cachedFull : null;
      final normalizedShort =
          (cachedShort != null && cachedShort.trim().isNotEmpty)
              ? cachedShort
              : normalizedFull;
      return {
        'full': normalizedFull,
        'short': normalizedShort,
      };
    }
  }

  /// Fetch cuaca saat ini, prakiraan, dan lokasi detail secara paralel
  /// untuk memangkas waktu tunggu jaringan. Setiap endpoint tetap mengisolasi
  /// error dan menerapkan fallback cache masing-masing.
  Future<WeatherBundle> fetchWeatherBundle({
    double? lat,
    double? lon,
  }) async {
    final currentFuture = fetchCurrentWeather(lat: lat, lon: lon);
    final forecastFuture = fetchForecast(lat: lat, lon: lon);
    final locationFuture = (lat != null && lon != null)
        ? fetchDetailedLocation(lat, lon)
        : Future<Map<String, String?>>.value(
            const {'full': null, 'short': null},
          );

    final (currentResult, forecastResult, locationMap) =
        await (currentFuture, forecastFuture, locationFuture).wait;

    return WeatherBundle(
      currentWeather: currentResult.data,
      forecastList: forecastResult.data,
      currentSource: currentResult.source,
      forecastSource: forecastResult.source,
      fetchedAt: currentResult.fetchedAt ?? forecastResult.fetchedAt,
      detailedLocation: locationMap['full'],
      shortLocation: locationMap['short'],
    );
  }

  /// Simpan data cuaca ke cache.
  /// [forecastList] hanya diteruskan jika tidak null dan tidak kosong.
  Future<void> saveWeatherToCache({
    required Map<String, dynamic> currentWeather,
    List<dynamic>? forecastList,
  }) async {
    await _cacheService.saveWeatherData(
      currentWeather: currentWeather,
      forecastList: (forecastList != null && forecastList.isNotEmpty)
          ? forecastList
          : null,
    );
  }

  /// Get cached location
  String? getCachedLocation() {
    return _cacheService.getCachedDetailedLocation();
  }

  /// Get cached short location
  String? getCachedShortLocation() {
    return _cacheService.getCachedShortLocation() ?? _cacheService.getCachedDetailedLocation();
  }

  /// Get cache time
  DateTime? getCacheTime() {
    return _cacheService.getWeatherCacheTime();
  }
}
