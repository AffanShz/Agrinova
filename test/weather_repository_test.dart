import 'package:flutter_test/flutter_test.dart';
import 'package:agrinova/data/repositories/weather_repository.dart';
import 'package:agrinova/data/datasources/weather_service.dart';
import 'package:agrinova/data/datasources/location_service.dart';
import 'package:agrinova/core/services/cache_service.dart';

class MockWeatherService extends WeatherService {
  bool shouldThrow = false;
  bool shouldThrowCurrent = false;
  bool shouldThrowForecast = false;
  Duration delay = Duration.zero;
  final List<String> events = [];

  @override
  Future<Map<String, dynamic>> fetchCurrentWeather(
      {required double lat, required double lon}) async {
    events.add('start:weather');
    if (delay > Duration.zero) {
      await Future.delayed(delay);
    }
    events.add('end:weather');
    if (shouldThrow || shouldThrowCurrent) {
      throw Exception('Network error');
    }
    return {
      'coord': {'lat': lat, 'lon': lon},
      'main': {'temp': 30.0, 'humidity': 80},
      'weather': [{'id': 800, 'main': 'Clear', 'description': 'Cerah', 'icon': '01d'}],
      'name': 'Bandung',
    };
  }

  @override
  Future<Map<String, dynamic>> fetchForecast(
      {required double lat, required double lon}) async {
    events.add('start:forecast');
    if (delay > Duration.zero) {
      await Future.delayed(delay);
    }
    events.add('end:forecast');
    if (shouldThrow || shouldThrowForecast) {
      throw Exception('Network error');
    }
    return {
      'list': [
        {
          'dt': 1600000000,
          'main': {'temp': 29.0},
          'weather': [{'id': 800, 'main': 'Clear', 'description': 'Cerah', 'icon': '01d'}],
        }
      ]
    };
  }
}

class MockLocationService extends LocationService {
  bool shouldThrow = false;
  Duration delay = Duration.zero;
  int callCount = 0;
  List<String>? events;

  @override
  Future<Map<String, String>> getDetailedLocation(double lat, double lon) async {
    callCount++;
    events?.add('start:location');
    if (delay > Duration.zero) {
      await Future.delayed(delay);
    }
    events?.add('end:location');
    if (shouldThrow) {
      throw Exception('Geocoding error');
    }
    return {
      'village': 'Cidadap',
      'district': 'Cidadap',
      'regency': 'Bandung',
      'province': 'Jawa Barat',
      'short': 'Cidadap, Bandung',
      'full': 'Cidadap, Bandung, Jawa Barat',
    };
  }
}

class MockCacheService extends CacheService {
  MockCacheService() : super.forTesting();

  Map<String, dynamic>? cachedWeather;
  List<dynamic>? cachedForecast;
  String? cachedDetailedLocation;
  String? cachedShortLocation;
  Map<String, double>? cachedCoordinates = {
    'latitude': -6.9175,
    'longitude': 107.6191,
  };
  bool isOffline = false;

  @override
  bool getOfflineMode() => isOffline;

  @override
  Map<String, dynamic>? getCachedCurrentWeather() => cachedWeather;

  @override
  List<dynamic>? getCachedForecast() => cachedForecast;

  @override
  Map<String, double>? getCachedCoordinates() => cachedCoordinates;

  @override
  String? getCachedDetailedLocation() => cachedDetailedLocation;

  @override
  String? getCachedShortLocation() => cachedShortLocation;

  @override
  Future<void> saveLocationData(
      String detailedLocation, String shortLocation, double lat, double lon) async {
    cachedDetailedLocation = detailedLocation;
    cachedShortLocation = shortLocation;
    cachedCoordinates = {'latitude': lat, 'longitude': lon};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WeatherRepository Tests', () {
    late WeatherRepository repository;
    late MockWeatherService mockWeatherService;
    late MockLocationService mockLocationService;
    late MockCacheService mockCacheService;

    setUp(() {
      mockWeatherService = MockWeatherService();
      mockLocationService = MockLocationService();
      mockCacheService = MockCacheService();
      repository = WeatherRepository(
        weatherService: mockWeatherService,
        locationService: mockLocationService,
        cacheService: mockCacheService,
      );
    });

    test('fetchCurrentWeather returns API data on success', () async {
      final result = await repository.fetchCurrentWeather(lat: -6.9, lon: 107.6);
      expect(result['name'], 'Bandung');
      expect(result['main']['temp'], 30.0);
    });

    test('fetchCurrentWeather falls back to cache when API fails and cache exists', () async {
      mockWeatherService.shouldThrow = true;
      mockCacheService.cachedWeather = {
        'main': {'temp': 26.0},
        'weather': [{'id': 801, 'main': 'Clouds', 'description': 'Berawan', 'icon': '02d'}],
        'name': 'Cached City',
      };

      final result = await repository.fetchCurrentWeather(lat: -6.9, lon: 107.6);
      expect(result['name'], 'Cached City');
      expect(result['main']['temp'], 26.0);
    });

    test('fetchCurrentWeather falls back to dummy when API fails and cache is empty', () async {
      mockWeatherService.shouldThrow = true;
      mockCacheService.cachedWeather = null;

      final result = await repository.fetchCurrentWeather(lat: -6.9, lon: 107.6);
      expect(result['name'], 'Lokasi Anda');
      expect(result.containsKey('main'), true);
      expect(result.containsKey('weather'), true);
    });

    test('fetchForecast returns forecast list on success', () async {
      final result = await repository.fetchForecast(lat: -6.9, lon: 107.6);
      expect(result.length, 1);
      expect(result.first['main']['temp'], 29.0);
    });

    test('fetchForecast falls back to dummy when API fails', () async {
      mockWeatherService.shouldThrow = true;
      mockCacheService.cachedForecast = null;

      final result = await repository.fetchForecast(lat: -6.9, lon: 107.6);
      expect(result.isNotEmpty, true);
      expect(result.first.containsKey('dt'), true);
      expect(result.first.containsKey('main'), true);
    });

    test('fetchWeatherBundle returns live weather, forecast, and location on success', () async {
      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentWeather['name'], 'Bandung');
      expect(bundle.currentWeather['main']['temp'], 30.0);
      expect(bundle.forecastList.length, 1);
      expect(bundle.forecastList.first['main']['temp'], 29.0);
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');
      expect(bundle.shortLocation, 'Cidadap, Bandung');
      expect(mockLocationService.callCount, 1);
      expect(mockCacheService.cachedDetailedLocation, 'Cidadap, Bandung, Jawa Barat');
      expect(mockCacheService.cachedShortLocation, 'Cidadap, Bandung');
    });

    test('fetchWeatherBundle runs all three endpoints concurrently under 350 ms', () async {
      const simulatedDelay = Duration(milliseconds: 200);
      mockWeatherService.delay = simulatedDelay;
      mockLocationService.delay = simulatedDelay;
      mockLocationService.events = mockWeatherService.events;

      // Baseline sequential timing check (3 x 200 ms >= 600 ms)
      final seqStopwatch = Stopwatch()..start();
      await repository.fetchCurrentWeather(lat: -6.9, lon: 107.6);
      await repository.fetchForecast(lat: -6.9, lon: 107.6);
      await repository.fetchDetailedLocation(-6.9, 107.6);
      seqStopwatch.stop();
      expect(seqStopwatch.elapsedMilliseconds, greaterThanOrEqualTo(600));

      // Reset event log and benchmark parallel bundle fetch
      mockWeatherService.events.clear();
      final parallelStopwatch = Stopwatch()..start();
      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);
      parallelStopwatch.stop();

      expect(parallelStopwatch.elapsedMilliseconds, lessThan(350));
      expect(bundle.currentWeather['name'], 'Bandung');
      expect(bundle.forecastList.length, 1);
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');

      // Regression guard: all three endpoints must start before any one completes
      expect(mockWeatherService.events.length, 6);
      expect(
        mockWeatherService.events.take(3).toSet(),
        equals({'start:weather', 'start:forecast', 'start:location'}),
      );
    });

    test('fetchWeatherBundle isolates current weather failure and preserves live forecast and location', () async {
      mockWeatherService.shouldThrowCurrent = true;
      mockCacheService.cachedWeather = null;

      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      // Failed endpoint falls back to dummy weather
      expect(bundle.currentWeather['name'], 'Lokasi Anda');
      // Other two endpoints still return live data
      expect(bundle.forecastList.length, 1);
      expect(bundle.forecastList.first['main']['temp'], 29.0);
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');
      expect(bundle.shortLocation, 'Cidadap, Bandung');
    });

    test('fetchWeatherBundle isolates forecast failure and preserves live weather and location', () async {
      mockWeatherService.shouldThrowForecast = true;
      mockCacheService.cachedForecast = null;

      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentWeather['name'], 'Bandung');
      expect(bundle.forecastList.length, 4); // Dummy forecast has 4 entries
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');
      expect(bundle.shortLocation, 'Cidadap, Bandung');
    });

    test('fetchWeatherBundle isolates location failure and preserves live weather and forecast', () async {
      mockLocationService.shouldThrow = true;
      mockCacheService.cachedDetailedLocation = 'Cached Desa, Bandung';
      mockCacheService.cachedShortLocation = 'Cached Bandung';

      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentWeather['name'], 'Bandung');
      expect(bundle.forecastList.length, 1);
      expect(bundle.detailedLocation, 'Cached Desa, Bandung');
      expect(bundle.shortLocation, 'Cached Bandung');
    });

    test('fetchWeatherBundle skips reverse geocoding when coordinates are null', () async {
      final bundle = await repository.fetchWeatherBundle(lat: null, lon: null);

      expect(mockLocationService.callCount, 0);
      expect(bundle.detailedLocation, isNull);
      expect(bundle.shortLocation, isNull);
      expect(bundle.currentWeather['name'], 'Bandung');
      expect(bundle.forecastList.length, 1);
    });

    test('fetchWeatherBundle skips reverse geocoding when only one coordinate is null', () async {
      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: null);

      expect(mockLocationService.callCount, 0);
      expect(bundle.detailedLocation, isNull);
      expect(bundle.shortLocation, isNull);
    });
  });
}
