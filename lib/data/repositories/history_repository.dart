import 'dart:convert';
import 'package:agrinova/data/models/prediction_history.dart';
import 'package:agrinova/data/datasources/pest_services.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:agrinova/core/services/app_logger.dart';

class HistoryRepository {
  final PestService _pestService;
  final CacheService _cacheService;

  String get _cacheKey {
    final uid = Supabase.instance.client.auth.currentUser?.id ?? 'anonymous';
    return 'prediction_history_cache_$uid';
  }

  HistoryRepository({
    required PestService pestService,
    required CacheService cacheService,
  })  : _pestService = pestService,
        _cacheService = cacheService;

  /// Fetch prediction history — tries Supabase first, falls back to local cache
  Future<List<PredictionHistory>> getHistory() async {
    try {
      final raw = await _pestService.fetchPredictionHistory();
      final items = raw.map((e) => PredictionHistory.fromMap(e)).toList();

      // Save to local cache for offline use
      await _saveToCache(items);
      return items;
    } catch (e) {
      AppLogger().debug('Agrinova', 'HistoryRepository: Supabase failed, trying cache... $e');
      return _loadFromCache();
    }
  }

  /// Delete a single history item by ID
  Future<void> deleteHistoryItem(String id) async {
    await _pestService.deletePredictionHistory(id);
    // Only update cache if it already exists — avoids wiping cache with empty list
    final cached = _loadFromCache();
    if (cached.isNotEmpty) {
      final updated = cached.where((item) => item.id != id).toList();
      await _saveToCache(updated);
    }
  }

  /// Delete all history
  Future<void> deleteAllHistory() async {
    await _pestService.deleteAllPredictionHistory();
    await _saveToCache([]);
  }

  // ─── Cache helpers ──────────────────────────────────────────────────────────

  Future<void> _saveToCache(List<PredictionHistory> items) async {
    try {
      final encoded = jsonEncode(items.map((e) => e.toMap()).toList());
      await _cacheService.saveRawData(_cacheKey, encoded);
    } catch (e) {
      AppLogger().debug('Agrinova', 'HistoryRepository: Failed to save cache: $e');
    }
  }

  List<PredictionHistory> _loadFromCache() {
    try {
      final raw = _cacheService.getRawData(_cacheKey);
      if (raw == null) return [];
      final list = jsonDecode(raw) as List;
      return list.map((e) => PredictionHistory.fromMap(Map<String, dynamic>.from(e))).toList();
    } catch (e) {
      AppLogger().debug('Agrinova', 'HistoryRepository: Cache parse error: $e');
      return [];
    }
  }
}
