import 'dart:async';
import 'dart:io';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/utils/security_validators.dart';

class PestService {
  SupabaseClient get _supabase {
    try {
      return Supabase.instance.client;
    } catch (e) {
      AppLogger().debug('Agrinova', 'Supabase not initialized: $e');
      throw Exception('Database service unavailable');
    }
  }

  // Timeout for database queries
  static const Duration _timeout = Duration(seconds: 10);
  // Timeout for image upload to Supabase Storage
  static const Duration _uploadTimeout = Duration(seconds: 45);

  Future<List<Map<String, dynamic>>> fetchPests({String? query}) async {
    try {
      AppLogger().debug('Agrinova', 'PestService: Fetching pests from Supabase...');

      var dbQuery = _supabase.from('hama').select();

      if (query != null && query.trim().isNotEmpty) {
        final escaped = SecurityValidators.escapePostgrestLike(query.trim());
        dbQuery = dbQuery.ilike('nama', '%$escaped%');
      }

      final response =
          await dbQuery.order('nama', ascending: true).timeout(_timeout);

      AppLogger().debug('Agrinova', 'PestService: Successfully fetched ${response.length} pests');
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error: $e');
      rethrow;
    }
  }

  /// Fetch a single pest by ID
  Future<Map<String, dynamic>?> fetchPestById(int id) async {
    try {
      final response = await _supabase
          .from('hama')
          .select()
          .eq('id', id)
          .maybeSingle()
          .timeout(_timeout);

      return response;
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error fetching pest by ID: $e');
      rethrow;
    }
  }

  /// Fetch a single pest by name
  Future<Map<String, dynamic>?> fetchPestByName(String name) async {
    try {
      final escapedName = SecurityValidators.escapePostgrestLike(name.trim());
      final response = await _supabase
          .from('hama')
          .select()
          .ilike('nama', escapedName)
          .maybeSingle()
          .timeout(_timeout);

      return response;
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error fetching pest by name: $e');
      return null;
    }
  }

  /// Map jenis tanaman -> nama tabel detail penyakit di Supabase
  static const Map<String, String> _diseaseTableByPlant = {
    'Tomat': 'penyakit_tomat',
    'Padi': 'penyakit_padi',
    'Teh': 'penyakit_teh',
  };

  /// Fetch detail penyakit dari tabel sesuai jenis tanaman.
  /// Tabel: penyakit_tomat / penyakit_padi / penyakit_teh (skema identik).
  Future<Map<String, dynamic>?> fetchDiseaseDetailByName({
    required String plantType,
    required String name,
  }) async {
    final table = _diseaseTableByPlant[plantType];
    if (table == null) {
      AppLogger().debug('Agrinova', 'PestService: No disease table for plant "$plantType"');
      return null;
    }

    try {
      final escapedName = SecurityValidators.escapePostgrestLike(name.trim());
      final response = await _supabase
          .from(table)
          .select()
          .ilike('nama_penyakit', escapedName)
          .maybeSingle()
          .timeout(_timeout);

      return response;
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error fetching disease from $table: $e');
      return null;
    }
  }

  /// Fetch tomato disease detail from penyakit_tomat table.
  /// Dipertahankan untuk kompatibilitas; delegasi ke [fetchDiseaseDetailByName].
  Future<Map<String, dynamic>?> fetchTomatoDiseaseByName(String name) {
    return fetchDiseaseDetailByName(plantType: 'Tomat', name: name);
  }

  /// Upload image to Supabase Storage
  Future<String> uploadImage(String filePath) async {
    try {
      // Validate session before upload — expired JWT causes RLS 403
      final session = _supabase.auth.currentSession;
      if (session == null) {
        throw Exception('Sesi tidak ditemukan. Silakan masuk kembali.');
      }
      final expiresAt = session.expiresAt;
      final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (expiresAt != null && nowSeconds >= expiresAt) {
        await _supabase.auth.refreshSession();
      }

      final file = File(filePath);
      if (!await file.exists()) {
        throw Exception('File tidak ditemukan.');
      }

      final length = await file.length();
      SecurityValidators.validateImageFileSize(
        length,
        maxBytes: SecurityValidators.defaultMaxImageBytes,
      );

      final bytes = await file.readAsBytes();
      final verifiedMime = SecurityValidators.validateImageBytes(
        bytes,
        maxBytes: SecurityValidators.defaultMaxImageBytes,
        allowHeic: false,
      );
      final extension = verifiedMime == 'image/png'
          ? 'png'
          : (verifiedMime == 'image/webp' ? 'webp' : 'jpg');
      final fileName = '${DateTime.now().millisecondsSinceEpoch}.$extension';
      final userId = _supabase.auth.currentUser?.id;
      if (userId == null) {
        throw Exception('User belum login. Tidak dapat mengunggah gambar.');
      }
      final path = 'history/$userId/$fileName';

      await _supabase.storage
          .from('images')
          .upload(path, file)
          .timeout(_uploadTimeout);

      final String publicUrl =
          _supabase.storage.from('images').getPublicUrl(path);
      return publicUrl;
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error uploading image: $e');
      rethrow;
    }
  }

  /// Save prediction result to history
  Future<void> savePredictionHistory(Map<String, dynamic> data) async {
    try {
      AppLogger().debug('Agrinova', 'PestService: Saving prediction history to Supabase...');
      // Ensure column names match schema: created_at is handled by DB default or passed here
      await _supabase.from('prediction_history').insert(data).timeout(_timeout);
      AppLogger().debug('Agrinova', 'PestService: Successfully saved prediction history');
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error saving history: $e');
      rethrow;
    }
  }

  /// Fetch all prediction history ordered by newest first
  Future<List<Map<String, dynamic>>> fetchPredictionHistory() async {
    try {
      AppLogger().debug('Agrinova', 'PestService: Fetching prediction history from Supabase...');
      final userId = _supabase.auth.currentUser?.id;
      if (userId == null) throw Exception('Sesi tidak ditemukan. Silakan masuk kembali.');
      final response = await _supabase
          .from('prediction_history')
          .select()
          .eq('user_id', userId)
          .order('created_at', ascending: false)
          .timeout(_timeout);
      AppLogger().debug('Agrinova', 'PestService: Fetched ${response.length} history items');
      return List<Map<String, dynamic>>.from(response);
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error fetching history: $e');
      rethrow;
    }
  }

  /// Delete a single prediction history item by its ID
  Future<void> deletePredictionHistory(String id) async {
    try {
      final userId = _supabase.auth.currentUser?.id;
      if (userId == null) throw Exception('Sesi tidak ditemukan. Silakan masuk kembali.');
      AppLogger().debug('Agrinova', 'PestService: Deleting history item $id...');
      await _supabase
          .from('prediction_history')
          .delete()
          .eq('id', id)
          .eq('user_id', userId)
          .timeout(_timeout);
      AppLogger().debug('Agrinova', 'PestService: Successfully deleted history item $id');
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error deleting history: $e');
      rethrow;
    }
  }

  /// Delete all prediction history records
  Future<void> deleteAllPredictionHistory() async {
    try {
      AppLogger().debug('Agrinova', 'PestService: Deleting all history...');
      final userId = _supabase.auth.currentUser?.id;
      if (userId == null) throw Exception('Sesi tidak ditemukan. Silakan masuk kembali.');
      await _supabase
          .from('prediction_history')
          .delete()
          .eq('user_id', userId)
          .timeout(_timeout);
      AppLogger().debug('Agrinova', 'PestService: Successfully deleted all history');
    } catch (e) {
      AppLogger().debug('Agrinova', 'PestService Error deleting all history: $e');
      rethrow;
    }
  }
}
