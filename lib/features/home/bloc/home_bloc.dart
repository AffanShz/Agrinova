import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:geolocator/geolocator.dart';

import 'package:agrinova/data/repositories/weather_repository.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/utils/weather_utils.dart';
import 'package:agrinova/core/services/app_logger.dart';

part 'home_event.dart';
part 'home_state.dart';

/// BLoC untuk mengelola state Home Screen
/// Menangani: loading data cuaca, caching, lokasi GPS, dan rekomendasi tanaman
class HomeBloc extends Bloc<HomeEvent, HomeState> {
  final WeatherRepository _weatherRepository;
  final CacheService _cacheService;

  HomeBloc({
    required WeatherRepository weatherRepository,
    required CacheService cacheService,
  })  : _weatherRepository = weatherRepository,
        _cacheService = cacheService,
        super(HomeInitial()) {
    on<LoadHomeData>(_onLoadHomeData);
    on<RefreshHomeData>(_onRefreshHomeData);
  }

  /// Handle event LoadHomeData - dipanggil saat aplikasi mulai
  Future<void> _onLoadHomeData(
    LoadHomeData event,
    Emitter<HomeState> emit,
  ) async {
    emit(const HomeLoading());

    // Check if offline mode is enabled
    final offlineMode = _cacheService.getOfflineMode();

    // Load dari cache dulu agar tampilan tidak kosong.
    // Jangan tandai isOnline: false saat koneksi normal masih mengambil data live;
    // indikator offline hanya aktif jika offlineMode aktif atau pengambilan data gagal.
    final cachedState = _loadFromCache(isOnline: !offlineMode);
    if (cachedState != null) {
      emit(cachedState);
    }

    // Jika offline mode aktif, hanya gunakan cache atau tampilkan state unavailable
    if (offlineMode) {
      if (cachedState == null) {
        emit(_buildUnavailableState());
      }
      return;
    }

    // Fetch data baru dari internet
    await _checkLocationPermissionAndFetch(emit, cachedState);
  }

  /// Handle event RefreshHomeData - dipanggil saat pull-to-refresh
  Future<void> _onRefreshHomeData(
    RefreshHomeData event,
    Emitter<HomeState> emit,
  ) async {
    // Jika state sekarang adalah HomeLoaded, gunakan sebagai base
    final currentState = state;

    // Check offline mode
    final offlineMode = _cacheService.getOfflineMode();
    if (offlineMode) {
      // Tetap di state sekarang, tidak bisa refresh saat offline
      return;
    }

    if (currentState is HomeLoaded) {
      emit(const HomeLoading(isRefreshing: true));
    } else {
      emit(const HomeLoading());
    }

    await _checkLocationPermissionAndFetch(
      emit,
      currentState is HomeLoaded ? currentState : null,
    );
  }

  /// Bangun state HomeLoaded ketika cuaca tidak tersedia dan cache kosong
  HomeLoaded _buildUnavailableState() {
    return HomeLoaded(
      currentWeather: null,
      forecastList: const [],
      currentSource: WeatherDataSource.unavailable,
      forecastSource: WeatherDataSource.unavailable,
      detailedLocation: _weatherRepository.getCachedLocation(),
      shortLocation: _weatherRepository.getCachedShortLocation(),
      lastSyncTime: _weatherRepository.getCacheTime(),
      isOnline: false,
      alertMessage: null,
      isRealTimeGps: false,
    );
  }

  /// Load data dari cache via repository
  HomeLoaded? _loadFromCache({required bool isOnline}) {
    try {
      final cachedWeather = _cacheService.getCachedCurrentWeather();
      final cachedForecast = _cacheService.getCachedForecast();
      final cachedLocation = _weatherRepository.getCachedLocation();
      final cachedShortLocation = _weatherRepository.getCachedShortLocation();
      final cacheTime = _weatherRepository.getCacheTime();

      if (cachedWeather != null) {
        final alertMessage = _generateRecommendation(cachedWeather);

        return HomeLoaded(
          currentWeather: cachedWeather,
          forecastList: cachedForecast ?? [],
          currentSource: WeatherDataSource.cached,
          forecastSource: cachedForecast != null
              ? WeatherDataSource.cached
              : WeatherDataSource.unavailable,
          detailedLocation: cachedLocation,
          shortLocation: cachedShortLocation,
          lastSyncTime: cacheTime,
          isOnline: isOnline,
          alertMessage: alertMessage,
        );
      }
    } catch (e) {
      AppLogger().debug('Agrinova', "Error loading cache: $e");
    }
    return null;
  }

  /// Check location permission dan fetch data
  Future<void> _checkLocationPermissionAndFetch(
    Emitter<HomeState> emit,
    HomeLoaded? fallbackState,
  ) async {
    // Skip if offline mode is enabled
    final offlineMode = _cacheService.getOfflineMode();
    if (offlineMode) {
      if (fallbackState != null) {
        emit(fallbackState.copyWith(isOnline: false));
      } else {
        emit(_buildUnavailableState());
      }
      return;
    }

    try {
      // Add timeout to prevent hanging on startup
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled()
          .timeout(const Duration(seconds: 5), onTimeout: () => false);

      if (!serviceEnabled) {
        AppLogger().debug('Agrinova', "Location service disabled or timed out");
        await _fetchData(emit, fallbackState);
        return;
      }

      LocationPermission permission = await Geolocator.checkPermission()
          .timeout(const Duration(seconds: 5),
              onTimeout: () => LocationPermission.denied);

      if (permission == LocationPermission.denied) {
        // Only wait 15 seconds for user response
        permission = await Geolocator.requestPermission().timeout(
            const Duration(seconds: 15),
            onTimeout: () => LocationPermission.denied);

        if (permission == LocationPermission.denied) {
          AppLogger().debug('Agrinova', "Location permission denied");
          await _fetchData(emit, fallbackState);
          return;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        AppLogger().debug('Agrinova', "Location permission denied forever");
        await _fetchData(emit, fallbackState);
        return;
      }

      // Gunakan akurasi Low agar lebih cepat mengunci lokasi
      Position position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.low,
        timeLimit: const Duration(seconds: 10),
      );

      await _fetchData(
        emit,
        fallbackState,
        lat: position.latitude,
        lon: position.longitude,
      );
    } catch (e) {
      AppLogger().debug('Agrinova', "Location error or timeout: $e");
      // Check offline mode again before fallback fetch
      if (!_cacheService.getOfflineMode()) {
        await _fetchData(emit, fallbackState);
      } else {
        if (fallbackState != null) {
          emit(fallbackState.copyWith(isOnline: false));
        } else {
          emit(_buildUnavailableState());
        }
      }
    }
  }

  /// Fetch data cuaca dari Repository
  Future<void> _fetchData(
    Emitter<HomeState> emit,
    HomeLoaded? fallbackState, {
    double? lat,
    double? lon,
  }) async {
    try {
      // Fetch weather, forecast, and location concurrently via Repository
      final bundle = await _weatherRepository.fetchWeatherBundle(
        lat: lat,
        lon: lon,
      );
      final current = bundle.currentWeather;
      final forecastList = bundle.forecastList;
      final locationStr = bundle.detailedLocation;
      final shortLocationStr = bundle.shortLocation;
      final isLiveCurrent =
          bundle.currentSource == WeatherDataSource.live && current != null;
      final isLiveForecast =
          bundle.forecastSource == WeatherDataSource.live &&
              forecastList.isNotEmpty;

      // Save to cache via Repository — hanya simpan data yang benar-benar live dari API
      if (isLiveCurrent) {
        await _weatherRepository.saveWeatherToCache(
          currentWeather: current,
          forecastList: isLiveForecast ? forecastList : null,
        );
      }

      // Generate rekomendasi tanaman hanya jika data cuaca tersedia
      final alertMessage =
          (bundle.currentSource != WeatherDataSource.unavailable &&
                  current != null)
              ? _generateRecommendation(current)
              : null;

      final DateTime? lastSyncTime;
      if (isLiveCurrent) {
        lastSyncTime = bundle.fetchedAt ?? DateTime.now();
      } else if (bundle.currentSource == WeatherDataSource.cached) {
        lastSyncTime = bundle.fetchedAt ?? _weatherRepository.getCacheTime();
      } else {
        lastSyncTime = _weatherRepository.getCacheTime();
      }

      emit(HomeLoaded(
        currentWeather: current,
        forecastList: forecastList,
        currentSource: bundle.currentSource,
        forecastSource: bundle.forecastSource,
        detailedLocation: locationStr ?? _weatherRepository.getCachedLocation(),
        shortLocation:
            shortLocationStr ?? _weatherRepository.getCachedShortLocation(),
        lastSyncTime: lastSyncTime,
        isOnline: bundle.currentSource == WeatherDataSource.live,
        alertMessage: alertMessage,
        isRealTimeGps: lat != null && lon != null,
      ));
    } catch (e) {
      AppLogger().debug('Agrinova', "Fetch data error: $e");
      // Jika error tapi sudah ada fallback state, gunakan itu
      if (fallbackState != null) {
        emit(fallbackState.copyWith(isOnline: false));
      } else {
        // Coba load dari cache sebagai last resort
        final cachedState = _loadFromCache(isOnline: false);
        if (cachedState != null) {
          emit(cachedState);
        } else {
          emit(_buildUnavailableState());
        }
      }
    }
  }

  /// Generate rekomendasi tanaman berdasarkan kondisi cuaca
  String? _generateRecommendation(Map<String, dynamic>? current) {
    if (current == null || current['weather'] == null) return null;

    final List<dynamic> weatherList = current['weather'];
    if (weatherList.isEmpty) return null;

    final conditionId = weatherList[0]['id'];
    if (conditionId is! int) return null;

    final temp = (current['main']?['temp'] as num?)?.round();
    if (temp != null) {
      WeatherUtils.updateTemperature(temp);
    }

    return WeatherUtils.getRecommendation(conditionId);
  }
}
