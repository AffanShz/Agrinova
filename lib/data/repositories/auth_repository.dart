import 'package:supabase_flutter/supabase_flutter.dart';

class AuthRepository {
  static const Duration _timeout = Duration(seconds: 20);

  SupabaseClient get _client => Supabase.instance.client;

  User? get currentUser => _client.auth.currentUser;

  Session? get currentSession => _client.auth.currentSession;

  Stream<AuthState> get onAuthStateChange => _client.auth.onAuthStateChange;

  Future<AuthResponse> signIn({
    required String email,
    required String password,
  }) async {
    return await _client.auth
        .signInWithPassword(
          email: email,
          password: password,
        )
        .timeout(_timeout);
  }

  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String fullName,
  }) async {
    return await _client.auth
        .signUp(
          email: email,
          password: password,
          data: {'full_name': fullName},
        )
        .timeout(_timeout);
  }

  Future<void> resetPassword({required String email}) async {
    await _client.auth.resetPasswordForEmail(email).timeout(_timeout);
  }

  Future<void> signOut() async {
    await _client.auth.signOut().timeout(_timeout);
  }
}
