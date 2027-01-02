import 'dart:async';
import 'dart:io';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:agrinova/core/services/secure_http_client.dart';
import 'package:agrinova/data/repositories/auth_repository.dart';
import 'package:agrinova/core/services/cache_service.dart';

part 'auth_event.dart';
part 'auth_state.dart';

class AuthBloc extends Bloc<AuthEvent, AuthState> {
  final AuthRepository _authRepository;
  final Future<void> Function() _restoreSubscription;
  final Future<void> Function() _clearCache;

  int _activeSignInAttemptId = 0;
  String? _pendingSignInEmail;
  StreamSubscription<sb.AuthState>? _lateSignInSubscription;

  AuthBloc({
    required AuthRepository authRepository,
    Future<void> Function()? onRestoreSubscription,
    Future<void> Function()? onClearCache,
  })  : _authRepository = authRepository,
        _restoreSubscription = onRestoreSubscription ??
            (() => CacheService().restoreSubscriptionOnLogin()),
        _clearCache = onClearCache ?? (() => CacheService().clearAllCache()),
        super(AuthInitial()) {
    on<AuthSignInRequested>(_onSignIn);
    on<AuthSignInCancelled>(_onSignInCancelled);
    on<_AuthLateSignInCompleted>(_onLateSignInCompleted);
    on<AuthSignUpRequested>(_onSignUp);
    on<AuthResetPasswordRequested>(_onResetPassword);
    on<AuthSignOutRequested>(_onSignOut);
  }

  void _cancelPendingLateSignIn() {
    _activeSignInAttemptId++;
    _pendingSignInEmail = null;
    _lateSignInSubscription?.cancel();
    _lateSignInSubscription = null;
  }

  bool _sessionMatchesEmail(sb.Session session, String expectedEmail) {
    final sessionEmail = session.user.email?.trim().toLowerCase();
    if (sessionEmail == null || sessionEmail.isEmpty) {
      return false;
    }
    return sessionEmail == expectedEmail;
  }

  void _onSignInCancelled(
    AuthSignInCancelled event,
    Emitter<AuthState> emit,
  ) {
    _cancelPendingLateSignIn();
  }

  Future<void> _onLateSignInCompleted(
    _AuthLateSignInCompleted event,
    Emitter<AuthState> emit,
  ) async {
    if (isClosed ||
        event.attemptId != _activeSignInAttemptId ||
        _pendingSignInEmail != event.email) {
      return;
    }
    _pendingSignInEmail = null;
    await _restoreSubscription();
    if (isClosed || event.attemptId != _activeSignInAttemptId) return;
    emit(AuthSuccess());
  }

  Future<void> _onSignIn(
    AuthSignInRequested event,
    Emitter<AuthState> emit,
  ) async {
    _cancelPendingLateSignIn();
    final attemptId = _activeSignInAttemptId;
    final requestedEmail = event.email.trim().toLowerCase();
    _pendingSignInEmail = requestedEmail;

    emit(AuthLoading());
    try {
      await _authRepository.signIn(
        email: event.email,
        password: event.password,
      );
      if (isClosed || attemptId != _activeSignInAttemptId) return;
      _pendingSignInEmail = null;
      // Restore subscription status dari Supabase metadata setelah login
      await _restoreSubscription();
      if (isClosed || attemptId != _activeSignInAttemptId) return;

      emit(AuthSuccess());
    } on TimeoutException catch (e) {
      if (isClosed || attemptId != _activeSignInAttemptId) return;

      // Cek apakah session sebenarnya sudah tersimpan tepat saat timeout terjadi.
      final existingSession = _authRepository.currentSession;
      if (existingSession != null &&
          _sessionMatchesEmail(existingSession, requestedEmail)) {
        _pendingSignInEmail = null;
        await _restoreSubscription();
        if (isClosed || attemptId != _activeSignInAttemptId) return;
        emit(AuthSuccess());
        return;
      }

      emit(AuthFailure(message: _parseError(e)));

      // Jika sudah ada session milik akun berbeda, jangan pantau login lama.
      if (existingSession != null) {
        _pendingSignInEmail = null;
        return;
      }

      // Pantau perubahan auth state untuk menangkap login yang selesai terlambat,
      // dengan guard terhadap pembatalan, navigasi keluar (close), atau akun berbeda.
      _lateSignInSubscription = _authRepository.onAuthStateChange.listen(
        (authState) {
          if (isClosed ||
              attemptId != _activeSignInAttemptId ||
              _pendingSignInEmail != requestedEmail) {
            _lateSignInSubscription?.cancel();
            _lateSignInSubscription = null;
            return;
          }

          if (authState.event == sb.AuthChangeEvent.signedOut) {
            _cancelPendingLateSignIn();
            return;
          }

          final session = authState.session;
          if (session != null &&
              (authState.event == sb.AuthChangeEvent.signedIn ||
                  authState.event == sb.AuthChangeEvent.tokenRefreshed)) {
            _lateSignInSubscription?.cancel();
            _lateSignInSubscription = null;
            if (_sessionMatchesEmail(session, requestedEmail)) {
              add(_AuthLateSignInCompleted(
                attemptId: attemptId,
                email: requestedEmail,
              ));
            } else {
              _pendingSignInEmail = null;
            }
          }
        },
      );
    } catch (e) {
      if (isClosed || attemptId != _activeSignInAttemptId) return;
      _pendingSignInEmail = null;
      emit(AuthFailure(message: _parseError(e)));
    }
  }

  Future<void> _onSignUp(
    AuthSignUpRequested event,
    Emitter<AuthState> emit,
  ) async {
    _cancelPendingLateSignIn();
    emit(AuthLoading());
    try {
      final response = await _authRepository.signUp(
        email: event.email,
        password: event.password,
        fullName: event.fullName,
      );
      // session null = email confirmation required
      if (response.session == null) {
        emit(const AuthFailure(
          message:
              'Registrasi berhasil! Cek email Anda untuk konfirmasi akun sebelum masuk.',
          isInfo: true,
        ));
      } else {
        emit(AuthSuccess());
      }
    } catch (e) {
      emit(AuthFailure(message: _parseError(e, isSignUp: true)));
    }
  }

  Future<void> _onResetPassword(
    AuthResetPasswordRequested event,
    Emitter<AuthState> emit,
  ) async {
    _cancelPendingLateSignIn();
    emit(AuthLoading());
    try {
      await _authRepository.resetPassword(email: event.email);
      emit(AuthResetPasswordSent());
    } catch (e) {
      emit(AuthFailure(message: _parseError(e)));
    }
  }

  Future<void> _onSignOut(
    AuthSignOutRequested event,
    Emitter<AuthState> emit,
  ) async {
    _cancelPendingLateSignIn();
    emit(AuthLoading());
    try {
      await _authRepository.signOut();
      await _clearCache();
      emit(AuthInitial());
    } catch (e) {
      emit(AuthFailure(message: _parseError(e)));
    }
  }

  @override
  Future<void> close() {
    _cancelPendingLateSignIn();
    return super.close();
  }

  String _parseError(Object e, {bool isSignUp = false}) {
    if (e is TimeoutException) {
      return isSignUp
          ? 'Koneksi lambat/terputus saat mendaftar. Jika email sudah terdaftar, silakan coba masuk.'
          : 'Koneksi lambat/terputus. Silakan periksa jaringan Anda lalu coba lagi.';
    }
    if (e is SocketException ||
        e is http.ClientException ||
        e is SecurityNetworkException ||
        e is HandshakeException) {
      return isSignUp
          ? 'Koneksi lambat/terputus saat mendaftar. Jika email sudah terdaftar, silakan coba masuk.'
          : 'Koneksi lambat/terputus. Silakan periksa jaringan Anda lalu coba lagi.';
    }

    final msg = e.toString();
    final lower = msg.toLowerCase();
    if (lower.contains('timeout') ||
        lower.contains('batas waktu') ||
        lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('network') ||
        lower.contains('connection')) {
      return isSignUp
          ? 'Koneksi lambat/terputus saat mendaftar. Jika email sudah terdaftar, silakan coba masuk.'
          : 'Koneksi lambat/terputus. Silakan periksa jaringan Anda lalu coba lagi.';
    }
    if (msg.contains('Invalid login credentials')) {
      return 'Email atau password salah.';
    }
    if (msg.contains('Email not confirmed')) {
      return 'Email belum dikonfirmasi. Periksa kotak masuk Anda.';
    }
    if (lower.contains('user already registered') ||
        lower.contains('already registered') ||
        lower.contains('already exists')) {
      return 'Email sudah terdaftar. Silakan coba masuk dengan email tersebut.';
    }
    if (msg.contains('Password should be at least')) {
      return 'Password minimal 6 karakter.';
    }
    if (msg.contains('Unable to validate email address')) {
      return 'Format email tidak valid.';
    }
    return 'Terjadi kesalahan. Coba lagi.';
  }
}
