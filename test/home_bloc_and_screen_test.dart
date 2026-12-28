import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/data/datasources/location_service.dart';
import 'package:agrinova/data/datasources/weather_service.dart';
import 'package:agrinova/data/repositories/weather_repository.dart';
import 'package:agrinova/features/home/bloc/home_bloc.dart';
import 'package:agrinova/features/home/screens/home_screen.dart';
import 'package:agrinova/features/home/widgets/quick_access.dart';
import 'package:agrinova/features/home/widgets/tips_list.dart';
import 'package:agrinova/widgets/custom_app_bar.dart';

class _FakeWeatherService extends WeatherService {
  bool shouldThrow = false;
  bool shouldThrowForecast = false;
  bool returnEmptyForecast = false;

  @override
  Future<Map<String, dynamic>> fetchCurrentWeather(
      {required double lat, required double lon}) async {
    if (shouldThrow) throw Exception('Network down');
    return {
      'coord': {'lat': lat, 'lon': lon},
      'main': {
        'temp': 29.0,
        'feels_like': 31.0,
        'temp_min': 26.0,
        'temp_max': 32.0,
        'humidity': 75,
      },
      'wind': {'speed': 2.5},
      'weather': [
        {'id': 800, 'main': 'Clear', 'description': 'Cerah', 'icon': '01d'}
      ],
      'dt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      'name': 'Subang',
    };
  }

  @override
  Future<Map<String, dynamic>> fetchForecast(
      {required double lat, required double lon}) async {
    if (shouldThrow || shouldThrowForecast) throw Exception('Network down');
    if (returnEmptyForecast) {
      return {'list': []};
    }
    return {
      'list': [
        {
          'dt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          'dt_txt': DateTime.now().toIso8601String(),
          'main': {'temp': 28.0},
          'weather': [
            {'id': 800, 'main': 'Clear', 'description': 'Cerah', 'icon': '01d'}
          ],
          'pop': 0.1,
        }
      ],
    };
  }
}

class _FakeLocationService extends LocationService {
  @override
  Future<Map<String, String>> getDetailedLocation(
      double lat, double lon) async {
    return {
      'short': 'Subang, Jawa Barat',
      'full': 'Desa Sukamandi, Subang, Jawa Barat',
    };
  }
}

class _FakeCacheService extends CacheService {
  _FakeCacheService() : super.forTesting();

  bool offlineMode = false;
  Map<String, dynamic>? cachedWeather;
  List<dynamic>? cachedForecast;
  DateTime? cacheTime;
  String? cachedLocation;
  String? cachedShortLocation;
  Map<String, double>? coords = {'latitude': -6.57, 'longitude': 107.76};
  int saveWeatherCount = 0;
  List<dynamic>? lastSavedForecast;

  @override
  bool getOfflineMode() => offlineMode;

  @override
  Map<String, dynamic>? getCachedCurrentWeather() => cachedWeather;

  @override
  List<dynamic>? getCachedForecast() => cachedForecast;

  @override
  DateTime? getWeatherCacheTime() => cacheTime;

  @override
  String? getCachedDetailedLocation() => cachedLocation;

  @override
  String? getCachedShortLocation() => cachedShortLocation;

  @override
  Map<String, double>? getCachedCoordinates() => coords;

  @override
  Future<void> saveWeatherData({
    required Map<String, dynamic> currentWeather,
    List<dynamic>? forecastList,
  }) async {
    saveWeatherCount++;
    lastSavedForecast = forecastList;
    cachedWeather = currentWeather;
    if (forecastList != null && forecastList.isNotEmpty) {
      cachedForecast = forecastList;
    }
    cacheTime = DateTime.now();
  }
}

class _RecordingHomeBloc extends Cubit<HomeState> implements HomeBloc {
  final List<HomeEvent> addedEvents = [];

  _RecordingHomeBloc(super.initialState);

  @override
  void add(HomeEvent event) {
    addedEvents.add(event);
  }

  @override
  void onEvent(HomeEvent event) {}

  @override
  void onTransition(Transition<HomeEvent, HomeState> transition) {}

  @override
  void on<E extends HomeEvent>(
    EventHandler<E, HomeState> handler, {
    EventTransformer<E>? transformer,
  }) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HomeBloc provenance tests', () {
    test(
        'emits HomeLoaded with isOnline: false and real cacheTime when WeatherService throws and cache exists',
        () async {
      final savedTime = DateTime(2026, 6, 1, 7, 15);
      final weatherService = _FakeWeatherService()..shouldThrow = true;
      final cacheService = _FakeCacheService()
        ..cacheTime = savedTime
        ..cachedWeather = {
          'main': {'temp': 27.0, 'humidity': 80},
          'weather': [
            {'id': 802, 'main': 'Clouds', 'description': 'Berawan', 'icon': '03d'}
          ],
          'name': 'Subang',
        }
        ..cachedForecast = [];
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 100));

      final loaded = states.whereType<HomeLoaded>().last;
      expect(loaded.isOnline, isFalse);
      expect(loaded.currentSource, WeatherDataSource.cached);
      expect(loaded.lastSyncTime, savedTime);
      expect(cacheService.saveWeatherCount, 0);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'emits HomeLoaded (not HomeError) with null currentWeather and unavailable source when WeatherService throws and cache is empty',
        () async {
      final weatherService = _FakeWeatherService()..shouldThrow = true;
      final cacheService = _FakeCacheService()
        ..cachedWeather = null
        ..cachedForecast = null
        ..cacheTime = null;
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 100));

      expect(states.whereType<HomeError>(), isEmpty);
      final loaded = states.whereType<HomeLoaded>().last;
      expect(loaded.currentWeather, isNull);
      expect(loaded.forecastList, isEmpty);
      expect(loaded.currentSource, WeatherDataSource.unavailable);
      expect(loaded.isOnline, isFalse);
      expect(loaded.alertMessage, isNull);
      expect(cacheService.saveWeatherCount, 0);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'emits HomeLoaded (not HomeError) with unavailable source in offline mode when cache is empty',
        () async {
      final weatherService = _FakeWeatherService();
      final cacheService = _FakeCacheService()
        ..offlineMode = true
        ..cachedWeather = null
        ..cachedForecast = null;
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 50));

      expect(states.whereType<HomeError>(), isEmpty);
      final loaded = states.whereType<HomeLoaded>().last;
      expect(loaded.currentWeather, isNull);
      expect(loaded.forecastList, isEmpty);
      expect(loaded.currentSource, WeatherDataSource.unavailable);
      expect(loaded.isOnline, isFalse);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'saves to cache and emits isOnline: true with live source when live API succeeds',
        () async {
      final weatherService = _FakeWeatherService()..shouldThrow = false;
      final cacheService = _FakeCacheService();
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 100));

      final loaded = states.whereType<HomeLoaded>().last;
      expect(loaded.isOnline, isTrue);
      expect(loaded.currentSource, WeatherDataSource.live);
      expect(loaded.currentWeather, isNotNull);
      expect(loaded.lastSyncTime, isNotNull);
      expect(cacheService.saveWeatherCount, 1);
      expect(cacheService.lastSavedForecast, isNotEmpty);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'LoadHomeData with cache and normal connection does not emit isOnline: false before live data arrives',
        () async {
      final savedTime = DateTime(2026, 6, 1, 7, 15);
      final weatherService = _FakeWeatherService()..shouldThrow = false;
      final cacheService = _FakeCacheService()
        ..offlineMode = false
        ..cacheTime = savedTime
        ..cachedWeather = {
          'main': {'temp': 26.0, 'humidity': 82},
          'weather': [
            {'id': 802, 'main': 'Clouds', 'description': 'Berawan', 'icon': '03d'}
          ],
          'name': 'Subang',
        }
        ..cachedForecast = [
          {
            'dt': savedTime.millisecondsSinceEpoch ~/ 1000,
            'dt_txt': savedTime.toIso8601String(),
            'main': {'temp': 26.0},
            'weather': [
              {'id': 802, 'main': 'Clouds', 'description': 'Berawan', 'icon': '03d'}
            ],
            'pop': 0.2,
          }
        ];
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 100));

      expect(states.first, isA<HomeLoading>());
      final loadedStates = states.whereType<HomeLoaded>().toList();
      expect(loadedStates, hasLength(2));

      // First HomeLoaded is warm-start from cache while live fetch is in progress:
      // must NOT flag isOnline: false.
      expect(loadedStates[0].currentSource, WeatherDataSource.cached);
      expect(loadedStates[0].isOnline, isTrue);
      expect(loadedStates[0].lastSyncTime, savedTime);

      // Second HomeLoaded is live data from API.
      expect(loadedStates[1].currentSource, WeatherDataSource.live);
      expect(loadedStates[1].isOnline, isTrue);
      expect(loadedStates.any((s) => !s.isOnline), isFalse);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'LoadHomeData with cache and normal connection only emits isOnline: false after live fetch fails',
        () async {
      final savedTime = DateTime(2026, 6, 1, 7, 15);
      final weatherService = _FakeWeatherService()..shouldThrow = true;
      final cacheService = _FakeCacheService()
        ..offlineMode = false
        ..cacheTime = savedTime
        ..cachedWeather = {
          'main': {'temp': 26.0, 'humidity': 82},
          'weather': [
            {'id': 802, 'main': 'Clouds', 'description': 'Berawan', 'icon': '03d'}
          ],
          'name': 'Subang',
        }
        ..cachedForecast = [];
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 100));

      expect(states.first, isA<HomeLoading>());
      final loadedStates = states.whereType<HomeLoaded>().toList();
      expect(loadedStates, hasLength(2));

      // Warm-start state stays online while live fetch is still pending.
      expect(loadedStates[0].currentSource, WeatherDataSource.cached);
      expect(loadedStates[0].isOnline, isTrue);

      // After live fetch fails, offline indicator is turned on.
      expect(loadedStates[1].currentSource, WeatherDataSource.cached);
      expect(loadedStates[1].isOnline, isFalse);
      expect(loadedStates[1].lastSyncTime, savedTime);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'LoadHomeData in offline mode with cache immediately emits isOnline: false',
        () async {
      final savedTime = DateTime(2026, 6, 1, 7, 15);
      final weatherService = _FakeWeatherService();
      final cacheService = _FakeCacheService()
        ..offlineMode = true
        ..cacheTime = savedTime
        ..cachedWeather = {
          'main': {'temp': 26.0, 'humidity': 82},
          'weather': [
            {'id': 802, 'main': 'Clouds', 'description': 'Berawan', 'icon': '03d'}
          ],
          'name': 'Subang',
        }
        ..cachedForecast = [];
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 50));

      expect(states.first, isA<HomeLoading>());
      final loadedStates = states.whereType<HomeLoaded>().toList();
      expect(loadedStates, hasLength(1));
      expect(loadedStates[0].currentSource, WeatherDataSource.cached);
      expect(loadedStates[0].isOnline, isFalse);
      expect(loadedStates[0].lastSyncTime, savedTime);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'does not save cached forecast as new data when only current weather is live',
        () async {
      final existingForecast = [
        {
          'dt': 1700000000,
          'dt_txt': '2026-05-01 12:00:00',
          'main': {'temp': 25.0},
          'weather': [
            {'id': 801, 'main': 'Clouds', 'description': 'Berawan', 'icon': '02d'}
          ],
          'pop': 0.3,
        }
      ];
      final weatherService = _FakeWeatherService()..shouldThrowForecast = true;
      final cacheService = _FakeCacheService()
        ..cachedForecast = existingForecast;
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 100));

      final loaded = states.whereType<HomeLoaded>().last;
      expect(loaded.currentSource, WeatherDataSource.live);
      expect(loaded.forecastSource, WeatherDataSource.cached);
      expect(cacheService.saveWeatherCount, 1);
      expect(cacheService.lastSavedForecast, isNull);
      expect(cacheService.cachedForecast, existingForecast);

      await sub.cancel();
      await bloc.close();
    });

    test(
        'does not save empty forecast when only current weather is live and forecast is unavailable or empty',
        () async {
      final weatherService = _FakeWeatherService()..returnEmptyForecast = true;
      final cacheService = _FakeCacheService()..cachedForecast = null;
      final repo = WeatherRepository(
        weatherService: weatherService,
        locationService: _FakeLocationService(),
        cacheService: cacheService,
      );
      final bloc = HomeBloc(
        weatherRepository: repo,
        cacheService: cacheService,
      );

      final states = <HomeState>[];
      final sub = bloc.stream.listen(states.add);

      bloc.add(LoadHomeData());
      await Future.delayed(const Duration(milliseconds: 100));

      final loaded = states.whereType<HomeLoaded>().last;
      expect(loaded.currentSource, WeatherDataSource.live);
      expect(loaded.forecastList, isEmpty);
      expect(cacheService.saveWeatherCount, 1);
      expect(cacheService.lastSavedForecast, isNull);
      expect(cacheService.cachedForecast, isNull);

      await sub.cancel();
      await bloc.close();
    });
  });

  group('HomeScreen and CustomAppBar widget tests', () {
    late Directory tempDir;

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp('agrinova_home_test_');
      Hive.init(tempDir.path);
      await Hive.openBox('settingsCache');
      await Hive.openBox('tipsCache');
      await Hive.openBox('weatherCache');
      await Hive.openBox('locationCache');
      // Keep offline mode true so TipsList skips network fetch in widget tests
      await Hive.box('settingsCache').put('offlineMode', true);
    });

    tearDownAll(() async {
      await Hive.close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets(
        'CustomAppBar shows Icons.cloud_off and offline label whenever isOnline is false',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomAppBar(
              isOnline: false,
              dataSource: WeatherDataSource.cached,
              lastSyncTime: DateTime.now().subtract(const Duration(hours: 2)),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byIcon(Icons.cloud_off), findsOneWidget);
      expect(find.byIcon(Icons.cloud_done), findsNothing);
      expect(find.textContaining('sync_offline'), findsOneWidget);
    });

    testWidgets(
        'CustomAppBar does not show offline indicator during online warm-start with cached data',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomAppBar(
              isOnline: true,
              dataSource: WeatherDataSource.cached,
              lastSyncTime: DateTime.now().subtract(const Duration(minutes: 5)),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byIcon(Icons.cloud_done), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off), findsNothing);
      expect(find.textContaining('sync_online'), findsOneWidget);
      expect(find.textContaining('sync_offline'), findsNothing);
    });

    testWidgets(
        'HomeScreen keeps CustomAppBar, TipsList, and QuickAccess rendered when currentWeather is null and retry button dispatches LoadHomeData',
        (tester) async {
      final fakeBloc = _RecordingHomeBloc(
        const HomeLoaded(
          currentWeather: null,
          forecastList: [],
          currentSource: WeatherDataSource.unavailable,
          forecastSource: WeatherDataSource.unavailable,
          isOnline: false,
          lastSyncTime: null,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BlocProvider<HomeBloc>.value(
            value: fakeBloc,
            child: const HomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CustomAppBar), findsOneWidget);
      expect(find.byType(TipsList), findsOneWidget);
      expect(find.byType(QuickAccess), findsOneWidget);
      expect(find.text('home.weather_unavailable_title'), findsOneWidget);
      expect(find.byIcon(Icons.cloud_off), findsAtLeastNWidgets(1));

      final retryButton = find.bySubtype<ElevatedButton>();
      expect(retryButton, findsOneWidget);
      expect(
        find.descendant(of: retryButton, matching: find.text('common.retry')),
        findsOneWidget,
      );
      await tester.tap(retryButton);
      await tester.pump();

      expect(fakeBloc.addedEvents.whereType<LoadHomeData>(), hasLength(1));

      await fakeBloc.close();
    });
  });
}
