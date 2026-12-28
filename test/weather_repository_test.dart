import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
      'weather': [
        {'id': 800, 'main': 'Clear', 'description': 'Cerah', 'icon': '01d'}
      ],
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
          'weather': [
            {'id': 800, 'main': 'Clear', 'description': 'Cerah', 'icon': '01d'}
          ],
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
  Future<Map<String, String>> getDetailedLocation(
      double lat, double lon) async {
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
  DateTime? weatherCacheTime;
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
  DateTime? getWeatherCacheTime() => weatherCacheTime;

  @override
  Map<String, double>? getCachedCoordinates() => cachedCoordinates;

  @override
  String? getCachedDetailedLocation() => cachedDetailedLocation;

  @override
  String? getCachedShortLocation() => cachedShortLocation;

  @override
  Future<void> saveLocationData(String detailedLocation, String shortLocation,
      double lat, double lon) async {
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

    test('fetchCurrentWeather returns live API data on success', () async {
      final result =
          await repository.fetchCurrentWeather(lat: -6.9, lon: 107.6);
      expect(result.source, WeatherDataSource.live);
      expect(result.data, isNotNull);
      expect(result.data!['name'], 'Bandung');
      expect(result.data!['main']['temp'], 30.0);
      expect(result.fetchedAt, isNotNull);
    });

    test(
        'fetchCurrentWeather falls back to cached data with cache timestamp when API fails and cache exists',
        () async {
      final savedTime = DateTime(2026, 5, 10, 8, 30);
      mockWeatherService.shouldThrow = true;
      mockCacheService.weatherCacheTime = savedTime;
      mockCacheService.cachedWeather = {
        'main': {'temp': 26.0},
        'weather': [
          {'id': 801, 'main': 'Clouds', 'description': 'Berawan', 'icon': '02d'}
        ],
        'name': 'Cached City',
      };

      final result =
          await repository.fetchCurrentWeather(lat: -6.9, lon: 107.6);
      expect(result.source, WeatherDataSource.cached);
      expect(result.fetchedAt, savedTime);
      expect(result.data!['name'], 'Cached City');
      expect(result.data!['main']['temp'], 26.0);
    });

    test(
        'fetchCurrentWeather returns unavailable with null data when API fails and cache is empty',
        () async {
      mockWeatherService.shouldThrow = true;
      mockCacheService.cachedWeather = null;

      final result =
          await repository.fetchCurrentWeather(lat: -6.9, lon: 107.6);
      expect(result.source, WeatherDataSource.unavailable);
      expect(result.data, isNull);
      expect(result.fetchedAt, isNull);
    });

    test('fetchForecast returns live forecast list on success', () async {
      final result = await repository.fetchForecast(lat: -6.9, lon: 107.6);
      expect(result.source, WeatherDataSource.live);
      expect(result.data.length, 1);
      expect(result.data.first['main']['temp'], 29.0);
    });

    test(
        'fetchForecast returns unavailable with empty list when API fails and cache is empty',
        () async {
      mockWeatherService.shouldThrow = true;
      mockCacheService.cachedForecast = null;

      final result = await repository.fetchForecast(lat: -6.9, lon: 107.6);
      expect(result.source, WeatherDataSource.unavailable);
      expect(result.data, isEmpty);
      expect(result.fetchedAt, isNull);
    });

    test(
        'fetchWeatherBundle returns live weather, forecast, and location on success',
        () async {
      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentSource, WeatherDataSource.live);
      expect(bundle.forecastSource, WeatherDataSource.live);
      expect(bundle.currentWeather!['name'], 'Bandung');
      expect(bundle.currentWeather!['main']['temp'], 30.0);
      expect(bundle.forecastList.length, 1);
      expect(bundle.forecastList.first['main']['temp'], 29.0);
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');
      expect(bundle.shortLocation, 'Cidadap, Bandung');
      expect(bundle.fetchedAt, isNotNull);
      expect(mockLocationService.callCount, 1);
      expect(mockCacheService.cachedDetailedLocation,
          'Cidadap, Bandung, Jawa Barat');
      expect(mockCacheService.cachedShortLocation, 'Cidadap, Bandung');
    });

    test(
        'fetchWeatherBundle returns unavailable weather and empty forecast when WeatherService throws and cache is empty',
        () async {
      mockWeatherService.shouldThrow = true;
      mockCacheService.cachedWeather = null;
      mockCacheService.cachedForecast = null;

      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentWeather, isNull);
      expect(bundle.forecastList, isEmpty);
      expect(bundle.currentSource, WeatherDataSource.unavailable);
      expect(bundle.forecastSource, WeatherDataSource.unavailable);
      expect(bundle.fetchedAt, isNull);
    });

    test(
        'fetchWeatherBundle runs all three endpoints concurrently under 350 ms',
        () async {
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
      expect(bundle.currentWeather!['name'], 'Bandung');
      expect(bundle.forecastList.length, 1);
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');

      // Regression guard: all three endpoints must start before any one completes
      expect(mockWeatherService.events.length, 6);
      expect(
        mockWeatherService.events.take(3).toSet(),
        equals({'start:weather', 'start:forecast', 'start:location'}),
      );
    });

    test(
        'fetchWeatherBundle isolates current weather failure and preserves live forecast and location',
        () async {
      mockWeatherService.shouldThrowCurrent = true;
      mockCacheService.cachedWeather = null;

      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentWeather, isNull);
      expect(bundle.currentSource, WeatherDataSource.unavailable);
      expect(bundle.forecastSource, WeatherDataSource.live);
      expect(bundle.forecastList.length, 1);
      expect(bundle.forecastList.first['main']['temp'], 29.0);
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');
      expect(bundle.shortLocation, 'Cidadap, Bandung');
    });

    test(
        'fetchWeatherBundle isolates forecast failure and preserves live weather and location',
        () async {
      mockWeatherService.shouldThrowForecast = true;
      mockCacheService.cachedForecast = null;

      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentSource, WeatherDataSource.live);
      expect(bundle.currentWeather!['name'], 'Bandung');
      expect(bundle.forecastSource, WeatherDataSource.unavailable);
      expect(bundle.forecastList, isEmpty);
      expect(bundle.detailedLocation, 'Cidadap, Bandung, Jawa Barat');
      expect(bundle.shortLocation, 'Cidadap, Bandung');
    });

    test(
        'fetchWeatherBundle isolates location failure and preserves live weather and forecast',
        () async {
      mockLocationService.shouldThrow = true;
      mockCacheService.cachedDetailedLocation = 'Cached Desa, Bandung';
      mockCacheService.cachedShortLocation = 'Cached Bandung';

      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: 107.6);

      expect(bundle.currentWeather!['name'], 'Bandung');
      expect(bundle.forecastList.length, 1);
      expect(bundle.detailedLocation, 'Cached Desa, Bandung');
      expect(bundle.shortLocation, 'Cached Bandung');
    });

    test('fetchWeatherBundle skips reverse geocoding when coordinates are null',
        () async {
      final bundle = await repository.fetchWeatherBundle(lat: null, lon: null);

      expect(mockLocationService.callCount, 0);
      expect(bundle.detailedLocation, isNull);
      expect(bundle.shortLocation, isNull);
      expect(bundle.currentWeather!['name'], 'Bandung');
      expect(bundle.forecastList.length, 1);
    });

    test(
        'fetchWeatherBundle skips reverse geocoding when only one coordinate is null',
        () async {
      final bundle = await repository.fetchWeatherBundle(lat: -6.9, lon: null);

      expect(mockLocationService.callCount, 0);
      expect(bundle.detailedLocation, isNull);
      expect(bundle.shortLocation, isNull);
    });
  });

  group('Real LocationService HTTP 500 fallback tests', () {
    test(
        'fetchDetailedLocation falls back to cached location when real LocationService receives HTTP 500',
        () async {
      final fakeClient = MockClient(
        (_) async => http.Response('Internal Server Error', 500),
      );
      final realLocationService = LocationService(client: fakeClient);
      final cacheService = MockCacheService()
        ..cachedDetailedLocation = 'Desa Sukamaju, Cianjur, Jawa Barat'
        ..cachedShortLocation = 'Cianjur, Jawa Barat';
      final repository = WeatherRepository(
        weatherService: MockWeatherService(),
        locationService: realLocationService,
        cacheService: cacheService,
      );

      final result = await repository.fetchDetailedLocation(-6.82, 107.14);

      expect(result['full'], 'Desa Sukamaju, Cianjur, Jawa Barat');
      expect(result['short'], 'Cianjur, Jawa Barat');
    });

    test(
        'fetchDetailedLocation returns null (never Jakarta, Indonesia) when real LocationService receives HTTP 500 and cache is empty',
        () async {
      final fakeClient = MockClient(
        (_) async => http.Response('Internal Server Error', 500),
      );
      final realLocationService = LocationService(client: fakeClient);
      final cacheService = MockCacheService()
        ..cachedDetailedLocation = null
        ..cachedShortLocation = null;
      final repository = WeatherRepository(
        weatherService: MockWeatherService(),
        locationService: realLocationService,
        cacheService: cacheService,
      );

      final result = await repository.fetchDetailedLocation(-6.82, 107.14);

      expect(result['full'], isNull);
      expect(result['short'], isNull);
      expect(result['full'], isNot('Jakarta, Indonesia'));
      expect(result['short'], isNot('Jakarta, Indonesia'));
    });
  });
}
