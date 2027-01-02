import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/core/services/connectivity_service.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/data/repositories/calendar_repository.dart';

part 'app_event.dart';
part 'app_state.dart';

/// Global BLoC untuk mengelola state aplikasi secara keseluruhan
/// Termasuk: inisialisasi, monitoring koneksi, dan offline mode
class AppBloc extends Bloc<AppEvent, AppState> {
  final CacheService _cacheService;
  final CalendarRepository? _calendarRepository;
  final ConnectivityService _connectivityService = ConnectivityService();
  StreamSubscription<bool>? _connectivitySubscription;

  AppBloc({
    required CacheService cacheService,
    CalendarRepository? calendarRepository,
  })  : _cacheService = cacheService,
        _calendarRepository = calendarRepository,
        super(AppInitial()) {
    on<AppStarted>(_onAppStarted);
    on<ConnectivityChanged>(_onConnectivityChanged);
    on<ToggleOfflineMode>(_onToggleOfflineMode);
    on<CompleteOnboarding>(_onCompleteOnboarding);
    on<AppLoggedIn>(_onAppLoggedIn);
    on<AppLoggedOut>(_onAppLoggedOut);
    on<AppResumed>(_onAppResumed);
  }

  void _triggerScheduleSyncIfOnline({
    required bool isConnected,
    required bool offlineModeEnabled,
  }) {
    final repo = _calendarRepository;
    if (repo == null || !isConnected || offlineModeEnabled) return;
    unawaited(
      repo.syncPendingSchedules().catchError((Object e) {
        AppLogger().debug(
          'Agrinova',
          'AppBloc: Schedule sync gagal di latar belakang: $e',
        );
        return 0;
      }),
    );
  }

  /// Handle aplikasi pertama kali dimulai
  Future<void> _onAppStarted(
    AppStarted event,
    Emitter<AppState> emit,
  ) async {
    emit(AppLoading());

    try {
      // Listen to connectivity changes via ConnectivityService
      // ConnectivityService broadcasts 'isOffline' (bool)
      _connectivitySubscription =
          _connectivityService.offlineStatusStream.listen((isOffline) {
        add(ConnectivityChanged(isConnected: !isOffline));
      });

      // Check initial connectivity & offline pref dari cache.
      // offlineMode = preferensi manual user; isConnected = status sistem
      // (ditulis oleh ConnectivityService / startup).
      final offlineModeEnabled = _cacheService.getUserPrefOfflineMode();
      final isConnected = _cacheService.isConnected();

      // Check for first time launch for Onboarding
      if (_cacheService.isFirstTime()) {
        emit(AppOnboarding());
        return;
      }

      // Check if user is already authenticated (safely handle uninitialized Supabase)
      User? currentUser;
      try {
        currentUser = Supabase.instance.client.auth.currentUser;
      } catch (e) {
        AppLogger().debug('Agrinova', 'AppBloc: Supabase not initialized or offline ($e)');
      }

      if (currentUser != null) {
        emit(AppReady(
          isConnected: isConnected,
          offlineModeEnabled: offlineModeEnabled,
        ));
        AppLogger().debug('Agrinova',
            'AppBloc: App ready. Connected: $isConnected, Offline mode: $offlineModeEnabled');
        // Sinkronkan subscription & jadwal dari server di latar belakang saat startup
        unawaited(_cacheService.syncSubscriptionFromServer());
        _triggerScheduleSyncIfOnline(
          isConnected: isConnected,
          offlineModeEnabled: offlineModeEnabled,
        );
      } else {
        emit(AppLogin());
        AppLogger().debug('Agrinova', 'AppBloc: No authenticated user, showing login screen.');
      }
    } catch (e) {
      AppLogger().debug('Agrinova', 'AppBloc Error: $e');
      emit(AppError(message: e.toString()));
    }
  }

  /// Handle perubahan status koneksi
  Future<void> _onConnectivityChanged(
    ConnectivityChanged event,
    Emitter<AppState> emit,
  ) async {
    await _cacheService.setConnected(event.isConnected);

    final currentState = state;
    if (currentState is AppReady) {
      emit(currentState.copyWith(isConnected: event.isConnected));
      AppLogger().debug('Agrinova', 'AppBloc: Connectivity changed to ${event.isConnected}');
      if (event.isConnected) {
        _triggerScheduleSyncIfOnline(
          isConnected: true,
          offlineModeEnabled: currentState.offlineModeEnabled,
        );
      }
    }
  }

  /// Handle toggle offline mode manual
  Future<void> _onToggleOfflineMode(
    ToggleOfflineMode event,
    Emitter<AppState> emit,
  ) async {
    final currentState = state;
    if (currentState is AppReady) {
      // Save preference
      await _cacheService.setOfflineMode(event.offlineMode);
      emit(currentState.copyWith(offlineModeEnabled: event.offlineMode));
      AppLogger().debug('Agrinova', 'AppBloc: Offline mode set to ${event.offlineMode}');
      if (!event.offlineMode) {
        _triggerScheduleSyncIfOnline(
          isConnected: currentState.isConnected,
          offlineModeEnabled: false,
        );
      }
    }
  }

  Future<void> _onCompleteOnboarding(
    CompleteOnboarding event,
    Emitter<AppState> emit,
  ) async {
    await _cacheService.setFirstTime(false);
    emit(AppLogin());
    AppLogger().debug('Agrinova', 'AppBloc: Onboarding complete, showing login screen.');
  }

  /// Handle user successfully logged in
  Future<void> _onAppLoggedIn(
    AppLoggedIn event,
    Emitter<AppState> emit,
  ) async {
    final offlineModeEnabled = _cacheService.getUserPrefOfflineMode();
    final isConnected = _cacheService.isConnected();

    emit(AppReady(
      isConnected: isConnected,
      offlineModeEnabled: offlineModeEnabled,
    ));
    AppLogger().debug('Agrinova', 'AppBloc: User logged in, app ready.');
    unawaited(_cacheService.syncSubscriptionFromServer());
    _triggerScheduleSyncIfOnline(
      isConnected: isConnected,
      offlineModeEnabled: offlineModeEnabled,
    );
  }

  /// Handle user logout
  FutureOr<void> _onAppLoggedOut(
    AppLoggedOut event,
    Emitter<AppState> emit,
  ) {
    emit(AppLogin());
    AppLogger().debug('Agrinova', 'AppBloc: User logged out, showing login screen.');
  }

  /// Revalidasi sesi saat aplikasi kembali ke foreground.
  /// Mendeteksi sesi yang dicabut dari server (logout jarak jauh,
  /// ganti password, token kedaluwarsa) dan menandai app offline.
  Future<void> _onAppResumed(
    AppResumed event,
    Emitter<AppState> emit,
  ) async {
    if (state is! AppReady) return;

    try {
      // Coba refresh token untuk revalidasi ke server. Jika refresh token
      // sudah tidak valid (sesi dicabut), server menolak -> AuthException.
      final refreshed = await Supabase.instance.client.auth.refreshSession();
      if (refreshed.session == null) {
        AppLogger().debug('Agrinova', 'AppBloc: Session revoked, showing login screen.');
        emit(AppLogin());
      } else {
        // Sync subscription & jadwal dari database saat app aktif kembali
        unawaited(_cacheService.syncSubscriptionFromServer());
        final current = state;
        if (current is AppReady) {
          _triggerScheduleSyncIfOnline(
            isConnected: current.isConnected,
            offlineModeEnabled: current.offlineModeEnabled,
          );
        }
      }
    } on AuthException catch (e) {
      // Refresh token ditolak server -> sesi dicabut / kedaluwarsa permanen
      AppLogger().debug('Agrinova', 'AppBloc: Session revoked ($e), showing login screen.');
      emit(AppLogin());
    } catch (e) {
      // Offline / jaringan gagal -> tetap di AppReady dan andalkan cache
      AppLogger().debug('Agrinova', 'AppBloc: Session revalidation failed ($e)');
    }
  }

  @override
  Future<void> close() {
    _connectivitySubscription?.cancel();
    return super.close();
  }
}
