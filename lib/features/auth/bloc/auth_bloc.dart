import 'dart:async';
import 'dart:io';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:http/http.dart' as http;
import 'package:agrinova/core/services/secure_http_client.dart';
import 'package:agrinova/data/repositories/auth_repository.dart';
import 'package:agrinova/core/services/cache_service.dart';

part 'auth_event.dart';
part 'auth_state.dart';

class AuthBloc extends Bloc<AuthEvent, AuthState> {
  final AuthRepository _authRepository;
  final Future<void> Function() _restoreSubscription;
  final Future<void> Function() _clearCache;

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
    on<AuthSignUpRequested>(_onSignUp);
    on<AuthResetPasswordRequested>(_onResetPassword);
    on<AuthSignOutRequested>(_onSignOut);
  }

  Future<void> _onSignIn(
    AuthSignInRequested event,
    Emitter<AuthState> emit,
  ) async {
    emit(AuthLoading());
    try {
      await _authRepository.signIn(
        email: event.email,
        password: event.password,
      );
      if (isClosed) return;
      // Restore subscription status dari Supabase metadata setelah login
      await _restoreSubscription();
      if (isClosed) return;

      emit(AuthSuccess());
    } catch (e) {
      if (isClosed) return;
      emit(AuthFailure(message: _parseError(e)));
    }
  }

  Future<void> _onSignUp(
    AuthSignUpRequested event,
    Emitter<AuthState> emit,
  ) async {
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
      emit(AuthFailure(message: _parseError(e)));
    }
  }

  Future<void> _onResetPassword(
    AuthResetPasswordRequested event,
    Emitter<AuthState> emit,
  ) async {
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
    emit(AuthLoading());
    try {
      await _authRepository.signOut();
      await _clearCache();
      emit(AuthInitial());
    } catch (e) {
      emit(AuthFailure(message: _parseError(e)));
    }
  }

  String _parseError(Object e) {
    if (e is TimeoutException ||
        e is SocketException ||
        e is http.ClientException ||
        e is SecurityNetworkException ||
        e is HandshakeException) {
      return 'Koneksi lambat atau terputus. Coba lagi.';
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
      return 'Koneksi lambat atau terputus. Coba lagi.';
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
