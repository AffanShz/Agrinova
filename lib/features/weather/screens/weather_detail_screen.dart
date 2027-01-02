import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:geolocator/geolocator.dart';
import 'package:easy_localization/easy_localization.dart';

import 'package:agrinova/data/repositories/weather_repository.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/features/weather/widgets/weather_widgets.dart';
import 'package:agrinova/core/services/app_logger.dart';

class WeatherDetailScreen extends StatefulWidget {
  final CacheService? cacheService;

  const WeatherDetailScreen({super.key, this.cacheService});

  @override
  State<WeatherDetailScreen> createState() => _WeatherDetailScreenState();
}

class _WeatherDetailScreenState extends State<WeatherDetailScreen> {
  late final WeatherRepository _weatherRepository;
  late final CacheService _cacheService;
  bool _isRepositoryInitialized = false;

  bool isLoading = true;
  String errorMessage = "";
  Map<String, dynamic>? currentWeather;
  List<dynamic> forecastList = [];
  String? detailedLocation;
  WeatherDataSource dataSource = WeatherDataSource.unavailable;
  DateTime? fetchedAt;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isRepositoryInitialized) {
      _weatherRepository = context.read<WeatherRepository>();
      _cacheService = widget.cacheService ?? CacheService();
      _loadData();
      _isRepositoryInitialized = true;
    }
  }

  @override
  void initState() {
    super.initState();
  }

  Future<void> _loadData() async {
    final offlineMode = _cacheService.getOfflineMode();
    if (offlineMode) {
      _loadFromCache(isOfflineOnly: true);
      return;
    }

    _loadFromCache(isOfflineOnly: false);
    await _fetchWeatherData();
  }

  void _loadFromCache({bool isOfflineOnly = true}) {
    final cachedWeather = _cacheService.getCachedCurrentWeather();
    final cachedForecast = _cacheService.getCachedForecast();
    final cachedLocation = _cacheService.getCachedDetailedLocation();
    final cacheTime = _cacheService.getWeatherCacheTime();

    if (!mounted) return;

    if (cachedWeather != null) {
      setState(() {
        currentWeather = cachedWeather;
        forecastList = cachedForecast ?? [];
        detailedLocation = cachedLocation;
        dataSource = WeatherDataSource.cached;
        fetchedAt = cacheTime;
        errorMessage = "";
        isLoading = false;
      });
    } else if (isOfflineOnly) {
      setState(() {
        currentWeather = null;
        forecastList = [];
        detailedLocation = cachedLocation;
        dataSource = WeatherDataSource.unavailable;
        fetchedAt = null;
        errorMessage = 'weather.offline_no_cache'.tr();
        isLoading = false;
      });
    }
  }

  Future<void> _fetchWeatherData() async {
    if (currentWeather == null && mounted) {
      setState(() {
        isLoading = true;
        errorMessage = "";
      });
    }

    try {
      double? lat;
      double? lon;

      final cachedCoords = _cacheService.getCachedCoordinates();
      if (cachedCoords != null) {
        lat = cachedCoords['latitude'];
        lon = cachedCoords['longitude'];
      }

      try {
        bool serviceEnabled = await Geolocator.isLocationServiceEnabled()
            .timeout(const Duration(seconds: 5), onTimeout: () => false);

        if (serviceEnabled) {
          LocationPermission permission = await Geolocator.checkPermission()
              .timeout(const Duration(seconds: 5),
                  onTimeout: () => LocationPermission.denied);

          if (permission == LocationPermission.denied) {
            permission = await Geolocator.requestPermission().timeout(
                const Duration(seconds: 15),
                onTimeout: () => LocationPermission.denied);
          }

          if (permission == LocationPermission.whileInUse ||
              permission == LocationPermission.always) {
            Position position = await Geolocator.getCurrentPosition(
                desiredAccuracy: LocationAccuracy.low,
                timeLimit: const Duration(seconds: 10));
            lat = position.latitude;
            lon = position.longitude;
          }
        }
      } catch (e) {
        AppLogger().warning('WeatherDetailScreen', 'Location error in WeatherDetail', e);
      }

      final bundle = await _weatherRepository.fetchWeatherBundle(
        lat: lat,
        lon: lon,
      );

      if (mounted) {
        if (bundle.currentWeather != null) {
          setState(() {
            currentWeather = bundle.currentWeather;
            forecastList = bundle.forecastList;
            detailedLocation =
                bundle.detailedLocation ?? _weatherRepository.getCachedLocation();
            dataSource = bundle.currentSource;
            fetchedAt = bundle.fetchedAt;
            isLoading = false;
            errorMessage = "";
          });
        } else {
          setState(() {
            if (currentWeather == null) {
              dataSource = WeatherDataSource.unavailable;
              fetchedAt = null;
              errorMessage = 'weather.load_error'.tr();
            }
            isLoading = false;
          });
        }
      }
    } catch (e) {
      AppLogger().warning('WeatherDetailScreen', 'Weather fetch error', e);
      if (currentWeather == null && mounted) {
        setState(() {
          dataSource = WeatherDataSource.unavailable;
          errorMessage = "weather.load_error".tr();
          isLoading = false;
        });
      } else if (mounted) {
        setState(() {
          isLoading = false;
        });
      }
    }
  }

  DateTime _resolveObservationDate(Map<String, dynamic> weather) {
    final dt = weather['dt'];
    if (dt is int) {
      return DateTime.fromMillisecondsSinceEpoch(dt * 1000);
    }
    if (dt is num) {
      return DateTime.fromMillisecondsSinceEpoch(dt.toInt() * 1000);
    }
    return fetchedAt ?? DateTime.now();
  }

  List<Map<String, dynamic>> _getDailyForecast() {
    Map<String, Map<String, dynamic>> dailyData = {};

    // 1. Add observation day from currentWeather data (if available)
    if (currentWeather != null) {
      final observationDate = _resolveObservationDate(currentWeather!);
      final observationKey = DateFormat('yyyy-MM-dd').format(observationDate);
      final main = currentWeather!['main'];
      final weather = currentWeather!['weather'][0];
      dailyData[observationKey] = {
        'date': observationDate,
        'minTemp': (main['temp_min'] as num?)?.toDouble() ??
            (main['temp'] as num).toDouble(),
        'maxTemp': (main['temp_max'] as num?)?.toDouble() ??
            (main['temp'] as num).toDouble(),
        'weatherMain': weather['main'],
        'icon': weather['icon'],
        'pop':
            0.0, // Current weather doesn't have pop, will be updated from forecast
      };
    }

    // 2. Process forecast data
    for (var item in forecastList) {
      DateTime date = DateTime.parse(item['dt_txt']);
      String dayKey = DateFormat('yyyy-MM-dd').format(date);

      double temp = (item['main']['temp'] as num).toDouble();
      double pop = (item['pop'] as num?)?.toDouble() ?? 0;
      String weatherMain = item['weather'][0]['main'];
      String icon = item['weather'][0]['icon'];

      if (!dailyData.containsKey(dayKey)) {
        dailyData[dayKey] = {
          'date': date,
          'minTemp': temp,
          'maxTemp': temp,
          'weatherMain': weatherMain,
          'icon': icon,
          'pop': pop,
        };
      } else {
        // Update min/max temps
        if (temp < dailyData[dayKey]!['minTemp']) {
          dailyData[dayKey]!['minTemp'] = temp;
        }
        if (temp > dailyData[dayKey]!['maxTemp']) {
          dailyData[dayKey]!['maxTemp'] = temp;
        }
        // Update pop to max value
        if (pop > (dailyData[dayKey]!['pop'] as double)) {
          dailyData[dayKey]!['pop'] = pop;
        }
        // Use midday weather for icon
        if (date.hour >= 11 && date.hour <= 14) {
          dailyData[dayKey]!['weatherMain'] = weatherMain;
          dailyData[dayKey]!['icon'] = icon;
        }
      }
    }

    // 3. Sort by date and take 7 days
    final sortedDays = dailyData.entries.toList()
      ..sort((a, b) =>
          (a.value['date'] as DateTime).compareTo(b.value['date'] as DateTime));

    return sortedDays.map((e) => e.value).take(7).toList();
  }

  String _formatCacheTimestamp(DateTime time) {
    try {
      return DateFormat('d MMM yyyy, HH:mm', 'id_ID').format(time);
    } catch (_) {
      return DateFormat('d MMM yyyy, HH:mm').format(time);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('weather.detail_title'.tr()),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () {
              if (!_cacheService.getOfflineMode()) {
                _fetchWeatherData();
              }
            },
          ),
        ],
      ),
      body: isLoading && currentWeather == null
          ? const Center(child: CircularProgressIndicator())
          : errorMessage.isNotEmpty && currentWeather == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.cloud_off, size: 64, color: Colors.grey),
                        const SizedBox(height: 16),
                        Text(errorMessage, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        ElevatedButton(
                          onPressed: _loadData,
                          child: Text('common.retry'.tr()),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    if (!_cacheService.getOfflineMode()) {
                      await _fetchWeatherData();
                    }
                  },
                  child: _buildContent(),
                ),
    );
  }

  Widget _buildOfflineFreshnessBanner() {
    final bannerText = fetchedAt != null
        ? 'weather.cached_banner'.tr(args: [_formatCacheTimestamp(fetchedAt!)])
        : 'weather.cached_banner_unknown'.tr();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.amber.shade100,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.shade700),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off, color: Colors.amber.shade900, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              bannerText,
              style: TextStyle(
                color: Colors.amber.shade900,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    if (currentWeather == null) return const SizedBox();

    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            if (dataSource == WeatherDataSource.cached)
              _buildOfflineFreshnessBanner(),
            // Main Weather Card (extracted widget)
            MainWeatherCard(
              currentWeather: currentWeather!,
              detailedLocation: detailedLocation,
              fetchedAt: fetchedAt,
            ),
            const SizedBox(height: 24),
            // Hourly Forecast Section
            HourlyForecastWidget(hourlyForecast: forecastList),
            // Daily Forecast Section
            DailyForecastWidget(dailyData: _getDailyForecast()),
          ],
        ),
      ),
    );
  }
}
