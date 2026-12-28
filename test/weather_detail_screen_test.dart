import 'dart:convert';
import 'dart:io';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/data/datasources/location_service.dart';
import 'package:agrinova/data/datasources/weather_service.dart';
import 'package:agrinova/data/repositories/weather_repository.dart';
import 'package:agrinova/features/weather/screens/weather_detail_screen.dart';
import 'package:agrinova/features/weather/widgets/daily_forecast_widget.dart';
import 'package:agrinova/features/weather/widgets/main_weather_card.dart';

class _InMemoryAssetLoader extends AssetLoader {
  final Map<String, dynamic> translations;

  const _InMemoryAssetLoader(this.translations);

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async {
    return translations;
  }
}

class _StubWeatherService extends WeatherService {
  @override
  Future<Map<String, dynamic>> fetchCurrentWeather(
      {required double lat, required double lon}) async {
    throw Exception('Offline');
  }

  @override
  Future<Map<String, dynamic>> fetchForecast(
      {required double lat, required double lon}) async {
    throw Exception('Offline');
  }
}

class _StubLocationService extends LocationService {
  @override
  Future<Map<String, String>> getDetailedLocation(
      double lat, double lon) async {
    return {'short': '', 'full': ''};
  }
}

class _TestCacheService extends CacheService {
  _TestCacheService() : super.forTesting();

  bool offlineMode = true;
  Map<String, dynamic>? cachedWeather;
  List<dynamic>? cachedForecast;
  String? cachedLocation;
  DateTime? cacheTime;

  @override
  bool getOfflineMode() => offlineMode;

  @override
  Map<String, dynamic>? getCachedCurrentWeather() => cachedWeather;

  @override
  List<dynamic>? getCachedForecast() => cachedForecast;

  @override
  String? getCachedDetailedLocation() => cachedLocation;

  @override
  DateTime? getWeatherCacheTime() => cacheTime;

  @override
  Map<String, double>? getCachedCoordinates() => null;
}

late Map<String, dynamic> _idTranslations;

Widget _wrapWithLocalization(Widget child) {
  return EasyLocalization(
    supportedLocales: const [Locale('id'), Locale('en')],
    path: 'assets/translations',
    fallbackLocale: const Locale('id'),
    startLocale: const Locale('id'),
    assetLoader: _InMemoryAssetLoader(_idTranslations),
    child: Builder(
      builder: (context) => MaterialApp(
        localizationsDelegates: context.localizationDelegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        home: child,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _idTranslations = json.decode(
      File('assets/translations/id.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    SharedPreferences.setMockInitialValues({});
    await EasyLocalization.ensureInitialized();
    await initializeDateFormatting('id_ID', null);
    await initializeDateFormatting('id', null);
  });

  testWidgets(
      'WeatherDetailScreen in offline mode with empty cache exits spinner immediately and shows error with working retry button',
      (tester) async {
    final cacheService = _TestCacheService()
      ..offlineMode = true
      ..cachedWeather = null
      ..cachedForecast = null;

    final repo = WeatherRepository(
      weatherService: _StubWeatherService(),
      locationService: _StubLocationService(),
      cacheService: cacheService,
    );

    await tester.pumpWidget(
      _wrapWithLocalization(
        RepositoryProvider<WeatherRepository>.value(
          value: repo,
          child: WeatherDetailScreen(cacheService: cacheService),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.cloud_off), findsOneWidget);
    expect(
      find.text('Mode offline aktif dan belum ada data cuaca tersimpan.'),
      findsOneWidget,
    );

    final retryButton = find.widgetWithText(ElevatedButton, 'Coba Lagi');
    expect(retryButton, findsOneWidget);

    // Populate cache and tap retry to verify button reloads data
    final cachedDate = DateTime(2026, 4, 15, 9, 0);
    cacheService.cachedWeather = {
      'main': {
        'temp': 27.0,
        'feels_like': 28.0,
        'temp_min': 24.0,
        'temp_max': 30.0,
        'humidity': 78,
      },
      'wind': {'speed': 2.0},
      'weather': [
        {'id': 801, 'main': 'Clouds', 'description': 'Berawan', 'icon': '02d'}
      ],
      'dt': cachedDate.millisecondsSinceEpoch ~/ 1000,
      'name': 'Garut',
    };
    cacheService.cacheTime = cachedDate;

    await tester.tap(retryButton);
    await tester.pumpAndSettle();

    expect(find.byType(MainWeatherCard), findsOneWidget);
    expect(
      find.text('Mode offline aktif dan belum ada data cuaca tersimpan.'),
      findsNothing,
    );
  });

  testWidgets(
      'WeatherDetailScreen with cached weather from an earlier day renders dt date on MainWeatherCard and DailyForecastWidget plus offline cache-age banner',
      (tester) async {
    final earlierDay = DateTime(2026, 3, 10, 10, 30);
    final cacheTime = DateTime(2026, 3, 10, 11, 0);

    final cacheService = _TestCacheService()
      ..offlineMode = true
      ..cacheTime = cacheTime
      ..cachedLocation = 'Lembang, Bandung Barat, Jawa Barat'
      ..cachedWeather = {
        'main': {
          'temp': 22.0,
          'feels_like': 23.0,
          'temp_min': 19.0,
          'temp_max': 25.0,
          'humidity': 85,
        },
        'wind': {'speed': 3.2},
        'weather': [
          {
            'id': 500,
            'main': 'Rain',
            'description': 'Hujan ringan',
            'icon': '10d'
          }
        ],
        'dt': earlierDay.millisecondsSinceEpoch ~/ 1000,
        'name': 'Lembang',
      }
      ..cachedForecast = [];

    final repo = WeatherRepository(
      weatherService: _StubWeatherService(),
      locationService: _StubLocationService(),
      cacheService: cacheService,
    );

    await tester.pumpWidget(
      _wrapWithLocalization(
        RepositoryProvider<WeatherRepository>.value(
          value: repo,
          child: WeatherDetailScreen(cacheService: cacheService),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(MainWeatherCard), findsOneWidget);
    expect(find.byType(DailyForecastWidget), findsOneWidget);

    // MainWeatherCard renders the cached observation date (Selasa, 10 Maret 2026), not today
    final expectedMainDate =
        DateFormat('EEEE, d MMMM yyyy', 'id_ID').format(earlierDay);
    expect(find.text(expectedMainDate), findsOneWidget);

    // DailyForecastWidget renders the earlier day's date instead of 'Hari Ini'
    expect(find.text('Hari Ini'), findsNothing);
    final expectedShortDate = DateFormat('d MMM', 'id').format(earlierDay);
    expect(find.text(expectedShortDate), findsOneWidget);

    // Offline cache-age banner is displayed with the real cache timestamp
    expect(find.byIcon(Icons.cloud_off), findsOneWidget);
    final expectedCacheTimestamp =
        DateFormat('d MMM yyyy, HH:mm', 'id_ID').format(cacheTime);
    expect(
      find.text(
        'Menampilkan data cuaca offline (terakhir diperbarui: $expectedCacheTimestamp)',
      ),
      findsOneWidget,
    );
  });
}
