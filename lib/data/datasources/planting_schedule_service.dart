import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/core/services/secure_http_client.dart';

/// Abstraksi akses cloud untuk tabel `planting_schedules`.
/// Memudahkan pengujian deterministik tanpa koneksi Supabase nyata.
abstract class PlantingScheduleRemoteDataSource {
  Future<List<Map<String, dynamic>>> fetchPage({
    required String userId,
    required int from,
    required int to,
  });

  Future<Map<String, dynamic>?> fetchByCloudId({
    required String userId,
    required int cloudId,
  });

  Future<List<Map<String, dynamic>>> findLegacyMatches({
    required String userId,
    required String plantName,
    required String plantingDate,
    required String? notes,
  });

  Future<Map<String, dynamic>> upsertModern(Map<String, dynamic> payload);

  Future<Map<String, dynamic>> insertLegacy(Map<String, dynamic> payload);

  Future<Map<String, dynamic>> updateByCloudId({
    required String userId,
    required int cloudId,
    required Map<String, dynamic> payload,
  });

  Future<void> deleteByCloudId({
    required String userId,
    required int cloudId,
  });

  Future<void> deleteByClientId({
    required String userId,
    required String clientId,
  });
}

/// Implementasi default menggunakan Supabase.
class SupabasePlantingScheduleRemoteDataSource
    implements PlantingScheduleRemoteDataSource {
  final SupabaseClient Function() _clientProvider;
  final Duration timeout;

  SupabasePlantingScheduleRemoteDataSource({
    SupabaseClient Function()? clientProvider,
    this.timeout = const Duration(seconds: 10),
  }) : _clientProvider = clientProvider ?? (() => Supabase.instance.client);

  SupabaseClient get _client => _clientProvider();

  @override
  Future<List<Map<String, dynamic>>> fetchPage({
    required String userId,
    required int from,
    required int to,
  }) async {
    final response = await _client
        .from('planting_schedules')
        .select()
        .eq('user_id', userId)
        .order('id', ascending: true)
        .range(from, to)
        .timeout(timeout);

    return (response as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  @override
  Future<Map<String, dynamic>?> fetchByCloudId({
    required String userId,
    required int cloudId,
  }) async {
    final response = await _client
        .from('planting_schedules')
        .select()
        .eq('id', cloudId)
        .eq('user_id', userId)
        .maybeSingle()
        .timeout(timeout);

    if (response == null) return null;
    return Map<String, dynamic>.from(response);
  }

  @override
  Future<List<Map<String, dynamic>>> findLegacyMatches({
    required String userId,
    required String plantName,
    required String plantingDate,
    required String? notes,
  }) async {
    var query = _client
        .from('planting_schedules')
        .select()
        .eq('user_id', userId)
        .eq('plant_name', plantName)
        .eq('planting_date', plantingDate);

    if (notes == null) {
      query = query.isFilter('notes', null);
    } else {
      query = query.eq('notes', notes);
    }

    final response = await query.order('id', ascending: true).timeout(timeout);
    return (response as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  @override
  Future<Map<String, dynamic>> upsertModern(
      Map<String, dynamic> payload) async {
    final response = await _client
        .from('planting_schedules')
        .upsert(payload, onConflict: 'user_id,client_id')
        .select()
        .single()
        .timeout(timeout);

    return Map<String, dynamic>.from(response);
  }

  @override
  Future<Map<String, dynamic>> insertLegacy(
      Map<String, dynamic> payload) async {
    final response = await _client
        .from('planting_schedules')
        .insert(payload)
        .select()
        .single()
        .timeout(timeout);

    return Map<String, dynamic>.from(response);
  }

  @override
  Future<Map<String, dynamic>> updateByCloudId({
    required String userId,
    required int cloudId,
    required Map<String, dynamic> payload,
  }) async {
    final response = await _client
        .from('planting_schedules')
        .update(payload)
        .eq('id', cloudId)
        .eq('user_id', userId)
        .select()
        .single()
        .timeout(timeout);

    return Map<String, dynamic>.from(response);
  }

  @override
  Future<void> deleteByCloudId({
    required String userId,
    required int cloudId,
  }) async {
    await _client
        .from('planting_schedules')
        .delete()
        .eq('id', cloudId)
        .eq('user_id', userId)
        .timeout(timeout);
  }

  @override
  Future<void> deleteByClientId({
    required String userId,
    required String clientId,
  }) async {
    await _client
        .from('planting_schedules')
        .delete()
        .eq('client_id', clientId)
        .eq('user_id', userId)
        .timeout(timeout);
  }
}

/// Service pengelola Jadwal Tanam dengan arsitektur Offline-First + Cloud Sync.
///
/// - Semua mutasi (tambah, ubah, hapus) ditulis ke Hive terlebih dahulu.
/// - `'id'` selalu merupakan integer key Hive dan tidak pernah ditimpa `cloud_id`.
/// - `tanggal_tanam` disimpan sebagai ISO-8601 UTC dan ditampilkan lokal di UI.
/// - Mendukung sinkronisasi single-flight, resolusi konflik LWW, multi-akun,
///   dan fallback skema database legacy per sesi.
class PlantingScheduleService {
  static const String boxName = 'plantingSchedule';
  static const String settingsBoxName = 'settingsCache';
  static const String lastScheduleUserIdKey = 'lastScheduleUserId';

  static const String syncStateSynced = 'synced';
  static const String syncStatePendingUpsert = 'pending_upsert';
  static const String syncStatePendingDelete = 'pending_delete';

  static const int defaultPageSize = 1000;

  final Box? _boxOverride;
  final Box? _settingsBoxOverride;
  final PlantingScheduleRemoteDataSource? _remoteOverride;
  final String? Function()? _userIdProvider;
  final bool Function()? _isOfflineProvider;
  final DateTime Function() _clock;
  final Duration? _localUtcOffsetOverride;
  final int _pageSize;
  final Random _random;

  final StreamController<void> _changesController =
      StreamController<void>.broadcast();

  /// Stream yang memancarkan sinyal setiap kali data jadwal berubah
  /// (termasuk setelah sinkronisasi selesai).
  Stream<void> get onSchedulesChanged => _changesController.stream;

  /// Fallback skema legacy berlaku hanya untuk sesi saat ini.
  bool _useLegacySchemaForSession = false;
  bool get isUsingLegacySchema => _useLegacySchemaForSession;

  /// Single-flight sync coordination & cancellation epoch.
  Future<int>? _inFlightSync;
  String? _inFlightSyncUserId;
  bool _needsRerun = false;
  int _syncEpoch = 0;

  /// Epoch sinkronisasi saat ini (bertambah setiap kali sync aktif dibatalkan, mis. saat logout).
  int get syncEpoch => _syncEpoch;

  /// Membatalkan sinkronisasi yang sedang berjalan agar tidak menulis ulang data
  /// atau memicu rekonsiliasi notifikasi setelah pembersihan logout.
  void invalidateActiveSync() {
    _syncEpoch++;
    _needsRerun = false;
    _inFlightSync = null;
    _inFlightSyncUserId = null;
  }

  void _markNeedsRerun(int syncEpoch) {
    if (_syncEpoch == syncEpoch) {
      _needsRerun = true;
    }
  }

  void _enableLegacySchemaForSession(int syncEpoch) {
    if (_syncEpoch == syncEpoch) {
      _useLegacySchemaForSession = true;
    }
  }

  PlantingScheduleService({
    Box? box,
    Box? settingsBox,
    PlantingScheduleRemoteDataSource? remoteDataSource,
    String? Function()? userIdProvider,
    bool Function()? isOfflineProvider,
    DateTime Function()? clock,
    Duration? localUtcOffsetOverride,
    int pageSize = defaultPageSize,
    Random? random,
  })  : _boxOverride = box,
        _settingsBoxOverride = settingsBox,
        _remoteOverride = remoteDataSource,
        _userIdProvider = userIdProvider,
        _isOfflineProvider = isOfflineProvider,
        _clock = clock ?? DateTime.now,
        _localUtcOffsetOverride = localUtcOffsetOverride,
        _pageSize = pageSize,
        _random = random ?? Random.secure();

  Box get _box {
    final override = _boxOverride;
    if (override != null) return override;
    if (!Hive.isBoxOpen(boxName)) {
      throw Exception('Hive box $boxName is not open');
    }
    return Hive.box(boxName);
  }

  Box? get _settingsBox {
    final override = _settingsBoxOverride;
    if (override != null) return override;
    return Hive.isBoxOpen(settingsBoxName) ? Hive.box(settingsBoxName) : null;
  }

  SupabaseClient? get _supabase {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  PlantingScheduleRemoteDataSource? get _remote {
    final override = _remoteOverride;
    if (override != null) return override;
    if (_supabase == null) return null;
    return SupabasePlantingScheduleRemoteDataSource(
      clientProvider: () => Supabase.instance.client,
    );
  }

  String? get activeUserId {
    final provider = _userIdProvider;
    if (provider != null) {
      final uid = provider();
      return (uid != null && uid.isNotEmpty) ? uid : null;
    }
    final uid = _supabase?.auth.currentUser?.id;
    return (uid != null && uid.isNotEmpty) ? uid : null;
  }

  bool get _isOfflineMode {
    final provider = _isOfflineProvider;
    if (provider != null) return provider();
    try {
      return CacheService().getOfflineMode();
    } catch (_) {
      final settings = _settingsBox;
      if (settings == null) return false;
      final offlinePref = settings.get('offlineMode') == true;
      final connected = settings.get('connected');
      final isDisconnected = connected is bool ? !connected : false;
      return offlinePref || isDisconnected;
    }
  }

  bool get isOnline =>
      _remote != null && activeUserId != null && !_isOfflineMode;

  /// Generate UUID v4 menggunakan [Random.secure()].
  static String generateUuidV4([Random? rng]) {
    final random = rng ?? Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    return '${hex(bytes[0])}${hex(bytes[1])}${hex(bytes[2])}${hex(bytes[3])}-'
        '${hex(bytes[4])}${hex(bytes[5])}-'
        '${hex(bytes[6])}${hex(bytes[7])}-'
        '${hex(bytes[8])}${hex(bytes[9])}-'
        '${hex(bytes[10])}${hex(bytes[11])}${hex(bytes[12])}${hex(bytes[13])}${hex(bytes[14])}${hex(bytes[15])}';
  }

  // ─── TIMEZONE & DATE HELPERS ────────────────────────────────────────────

  DateTime _nowUtc() => _clock().toUtc();

  /// Konversi UTC DateTime ke komponen waktu lokal (mendukung override offset untuk tes WIB/WITA/WIT).
  DateTime toLocalWallTime(DateTime dt) {
    final utc = dt.toUtc();
    final offsetOverride = _localUtcOffsetOverride;
    if (offsetOverride != null) {
      final shifted = utc.add(offsetOverride);
      return DateTime(
        shifted.year,
        shifted.month,
        shifted.day,
        shifted.hour,
        shifted.minute,
        shifted.second,
        shifted.millisecond,
        shifted.microsecond,
      );
    }
    return utc.toLocal();
  }

  /// Konversi komponen waktu lokal ke UTC (mendukung override offset untuk tes WIB/WITA/WIT).
  DateTime fromLocalWallTime(
    int year,
    int month,
    int day, [
    int hour = 0,
    int minute = 0,
    int second = 0,
  ]) {
    final offsetOverride = _localUtcOffsetOverride;
    if (offsetOverride != null) {
      return DateTime.utc(year, month, day, hour, minute, second)
          .subtract(offsetOverride);
    }
    return DateTime(year, month, day, hour, minute, second).toUtc();
  }

  String _formatLocalDateOnly(DateTime utcOrLocal) {
    final local = toLocalWallTime(utcOrLocal);
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  DateTime _parseDateToUtc(dynamic value) {
    if (value is DateTime) return value.toUtc();
    final raw = value?.toString().trim() ?? '';
    if (raw.isEmpty) return DateTime.utc(2000, 1, 1);

    // Date-only format YYYY-MM-DD: tafsirkan sebagai tanggal lokal 00:00
    final dateOnlyMatch = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(raw);
    if (dateOnlyMatch != null) {
      return fromLocalWallTime(
        int.parse(dateOnlyMatch.group(1)!),
        int.parse(dateOnlyMatch.group(2)!),
        int.parse(dateOnlyMatch.group(3)!),
      );
    }

    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return DateTime.utc(2000, 1, 1);

    // Jika string tidak mengandung penanda zona waktu, tafsirkan sebagai waktu lokal
    if (!parsed.isUtc && _localUtcOffsetOverride != null) {
      return fromLocalWallTime(
        parsed.year,
        parsed.month,
        parsed.day,
        parsed.hour,
        parsed.minute,
        parsed.second,
      );
    }
    return parsed.toUtc();
  }

  DateTime? _tryParseUtc(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc();
    final parsed = DateTime.tryParse(value.toString());
    return parsed?.toUtc();
  }

  int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  List<Map<String, dynamic>> _sortSchedules(List<Map<String, dynamic>> list) {
    list.sort((a, b) => _parseDateToUtc(a['tanggal_tanam'])
        .compareTo(_parseDateToUtc(b['tanggal_tanam'])));
    return list;
  }

  void _notifyChanged() {
    if (!_changesController.isClosed) {
      _changesController.add(null);
    }
  }

  // ─── NORMALIZATION & OWNERSHIP ──────────────────────────────────────────

  String? _getLastScheduleUserId() {
    final val = _settingsBox?.get(lastScheduleUserIdKey);
    final str = val?.toString().trim();
    return (str != null && str.isNotEmpty) ? str : null;
  }

  Future<void> _setLastScheduleUserId(String userId) async {
    if (userId.isEmpty) return;
    final settings = _settingsBox;
    if (settings != null && settings.get(lastScheduleUserIdKey) != userId) {
      await settings.put(lastScheduleUserIdKey, userId);
    }
  }

  /// Normalisasi entri Hive legacy tanpa kehilangan data.
  /// Entri legacy tanpa `owner_user_id` hanya boleh diklaim oleh [currentUserId]
  /// jika `lastScheduleUserId` kosong atau cocok dengan [currentUserId].
  Future<void> normalizeLegacyEntries({
    String? forUserId,
    int? expectedSyncEpoch,
  }) async {
    if (expectedSyncEpoch != null && _syncEpoch != expectedSyncEpoch) return;
    final uid = forUserId ?? activeUserId;
    final lastUserId = _getLastScheduleUserId();
    final entries = _box.toMap();

    for (final entry in entries.entries) {
      if (expectedSyncEpoch != null && _syncEpoch != expectedSyncEpoch) return;
      final rawValue = entry.value;
      if (rawValue is! Map) continue;

      final map = Map<String, dynamic>.from(rawValue);
      bool changed = false;

      // Jangan pernah menyimpan 'id' berbeda dari Hive key di dalam map tersimpan
      if (map.containsKey('id') && map['id'] != entry.key) {
        map.remove('id');
        changed = true;
      }

      // client_id
      final existingClientId = map['client_id']?.toString().trim();
      if (existingClientId == null || existingClientId.isEmpty) {
        map['client_id'] = generateUuidV4(_random);
        changed = true;
      }

      // tanggal_tanam -> ISO-8601 UTC
      final rawTanggal = map['tanggal_tanam'];
      final normalizedUtcDate = _parseDateToUtc(rawTanggal).toIso8601String();
      if (rawTanggal?.toString() != normalizedUtcDate) {
        map['tanggal_tanam'] = normalizedUtcDate;
        changed = true;
      }

      // cloud_id
      final cloudId = _asInt(map['cloud_id']);
      if (map['cloud_id'] != cloudId) {
        map['cloud_id'] = cloudId;
        changed = true;
      }

      // sync_state & is_synced
      final existingSyncState = map['sync_state']?.toString();
      if (existingSyncState != syncStateSynced &&
          existingSyncState != syncStatePendingUpsert &&
          existingSyncState != syncStatePendingDelete) {
        final wasSynced = map['is_synced'] == true;
        map['sync_state'] =
            wasSynced ? syncStateSynced : syncStatePendingUpsert;
        changed = true;
      }
      final expectedIsSynced = map['sync_state'] == syncStateSynced;
      if (map['is_synced'] != expectedIsSynced) {
        map['is_synced'] = expectedIsSynced;
        changed = true;
      }

      // updated_at (ISO-8601 UTC)
      final parsedUpdatedAt = _tryParseUtc(map['updated_at']);
      if (parsedUpdatedAt == null) {
        map['updated_at'] = expectedIsSynced
            ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
                .toIso8601String()
            : _nowUtc().toIso8601String();
        changed = true;
      } else {
        final iso = parsedUpdatedAt.toIso8601String();
        if (map['updated_at'] != iso) {
          map['updated_at'] = iso;
          changed = true;
        }
      }

      // deleted_at
      if (!map.containsKey('deleted_at')) {
        map['deleted_at'] = null;
        changed = true;
      }

      // local_rev
      final rev = _asInt(map['local_rev']);
      if (rev == null || rev < 1) {
        map['local_rev'] = 1;
        changed = true;
      }

      // push_attempted
      if (map['push_attempted'] is! bool) {
        map['push_attempted'] = cloudId != null;
        changed = true;
      }

      // owner_user_id claiming rule
      final existingOwner = map['owner_user_id']?.toString().trim();
      if (existingOwner == null || existingOwner.isEmpty) {
        if (uid != null &&
            (lastUserId == null || lastUserId == uid)) {
          map['owner_user_id'] = uid;
          changed = true;
        } else if (lastUserId != null) {
          // Milik akun sebelumnya — tandai agar tidak pernah diklaim akun lain
          map['owner_user_id'] = lastUserId;
          changed = true;
        }
      }

      if (changed) {
        if (expectedSyncEpoch != null && _syncEpoch != expectedSyncEpoch) {
          return;
        }
        await _box.put(entry.key, map);
      }
    }

    if (expectedSyncEpoch != null && _syncEpoch != expectedSyncEpoch) return;
    if (uid != null) {
      await _setLastScheduleUserId(uid);
    }
  }

  Map<String, dynamic> _buildRecord({
    required String namaTanaman,
    required DateTime tanggalTanamUtc,
    required String? catatan,
    required String clientId,
    required String? ownerUserId,
    required int? cloudId,
    required String syncState,
    required DateTime updatedAtUtc,
    required String? deletedAtUtc,
    required int localRev,
    required bool pushAttempted,
  }) =>
      {
        'nama_tanaman': namaTanaman,
        'tanggal_tanam': tanggalTanamUtc.toUtc().toIso8601String(),
        'catatan': catatan,
        'client_id': clientId,
        'owner_user_id': ownerUserId,
        'cloud_id': cloudId,
        'sync_state': syncState,
        'is_synced': syncState == syncStateSynced,
        'updated_at': updatedAtUtc.toUtc().toIso8601String(),
        'deleted_at': deletedAtUtc,
        'local_rev': localRev,
        'push_attempted': pushAttempted,
      };

  // ─── LOCAL READS ────────────────────────────────────────────────────────

  /// Membaca semua jadwal aktif (bukan tombstone) milik akun aktif.
  Future<List<Map<String, dynamic>>> fetchSchedules() async {
    final uid = activeUserId;
    await normalizeLegacyEntries(forUserId: uid);
    return _readActiveSchedulesForUser(uid);
  }

  List<Map<String, dynamic>> _readActiveSchedulesForUser(String? uid) {
    final result = <Map<String, dynamic>>[];
    final data = _box.toMap();

    for (final entry in data.entries) {
      if (entry.key is! int || entry.value is! Map) continue;
      final map = Map<String, dynamic>.from(entry.value as Map);
      final owner = map['owner_user_id']?.toString();

      if (uid != null) {
        if (owner != uid) continue;
      } else {
        if (owner != null && owner.isNotEmpty) continue;
      }

      if (map['sync_state'] == syncStatePendingDelete) continue;

      map['id'] = entry.key as int;
      result.add(map);
    }

    return _sortSchedules(result);
  }

  /// Jumlah jadwal yang belum tersinkron (pending_upsert / pending_delete) milik akun aktif.
  int countUnsyncedSchedules({String? userId}) {
    final uid = userId ?? activeUserId;
    if (uid == null) return 0;

    int count = 0;
    for (final entry in _box.toMap().entries) {
      if (entry.value is! Map) continue;
      final map = entry.value as Map;
      final owner = map['owner_user_id']?.toString();
      if (owner != uid) continue;
      final state = map['sync_state']?.toString();
      if (state == syncStatePendingUpsert ||
          state == syncStatePendingDelete ||
          (state == null && map['is_synced'] != true)) {
        count++;
      }
    }
    return count;
  }

  /// Mengembalikan semua integer Hive key yang ada di box (untuk pembersihan notifikasi).
  List<int> getKnownScheduleIds({String? userId}) {
    final uid = userId ?? activeUserId;
    final ids = <int>[];
    for (final entry in _box.toMap().entries) {
      if (entry.key is! int || entry.value is! Map) continue;
      if (uid != null) {
        final owner = (entry.value as Map)['owner_user_id']?.toString();
        if (owner != uid) continue;
      }
      ids.add(entry.key as int);
    }
    return ids;
  }

  /// Hapus semua jadwal lokal milik [userId] (misal saat logout manual).
  /// Data pending milik akun lain tidak disentuh.
  Future<List<int>> clearSchedulesForUser(String? userId) async {
    invalidateActiveSync();
    final effectiveUserId =
        (userId != null && userId.isNotEmpty) ? userId : _getLastScheduleUserId();
    final removedIds = <int>[];
    final keysToDelete = <dynamic>[];

    for (final entry in _box.toMap().entries) {
      final raw = entry.value;
      if (raw is! Map) continue;
      final owner = raw['owner_user_id']?.toString().trim();
      final state = raw['sync_state']?.toString();
      final hasOwner = owner != null && owner.isNotEmpty;
      final isPending =
          state == syncStatePendingUpsert || state == syncStatePendingDelete;

      if (isPending && hasOwner) {
        if (effectiveUserId == null || owner != effectiveUserId) {
          // Pertahankan entri pending milik akun lain (atau jika user aktif tidak diketahui)
          continue;
        }
      }

      keysToDelete.add(entry.key);
      if (entry.key is int) {
        removedIds.add(entry.key as int);
      }
    }

    for (final key in keysToDelete) {
      await _box.delete(key);
    }
    _notifyChanged();
    return removedIds;
  }

  // ─── LOCAL-FIRST MUTATIONS ──────────────────────────────────────────────

  Future<int> addSchedule({
    required String namaTanaman,
    required DateTime tanggalTanam,
    String? catatan,
  }) async {
    final uid = activeUserId;
    await normalizeLegacyEntries(forUserId: uid);

    final nowUtc = _nowUtc();
    final tanggalUtc = _parseDateToUtc(tanggalTanam);

    final record = _buildRecord(
      namaTanaman: namaTanaman,
      tanggalTanamUtc: tanggalUtc,
      catatan: catatan,
      clientId: generateUuidV4(_random),
      ownerUserId: uid,
      cloudId: null,
      syncState: syncStatePendingUpsert,
      updatedAtUtc: nowUtc,
      deletedAtUtc: null,
      localRev: 1,
      pushAttempted: false,
    );

    final id = await _box.add(record);
    if (uid != null) {
      await _setLastScheduleUserId(uid);
    }
    _notifyChanged();
    return id;
  }

  Future<void> updateSchedule({
    required int id,
    required String namaTanaman,
    required DateTime tanggalTanam,
    String? catatan,
  }) async {
    final uid = activeUserId;
    await normalizeLegacyEntries(forUserId: uid);

    final raw = _box.get(id);
    if (raw is! Map) {
      throw StateError('Jadwal dengan ID $id tidak ditemukan');
    }
    final existing = Map<String, dynamic>.from(raw);
    final owner = existing['owner_user_id']?.toString().trim();
    final hasOwner = owner != null && owner.isNotEmpty;
    if (uid != null) {
      if (owner != uid) {
        throw StateError('Jadwal tidak dimiliki oleh akun aktif');
      }
    } else if (hasOwner) {
      throw StateError('Jadwal tidak dapat diubah tanpa akun aktif');
    }

    final currentRev = _asInt(existing['local_rev']) ?? 1;
    final clientId = existing['client_id']?.toString().isNotEmpty == true
        ? existing['client_id'].toString()
        : generateUuidV4(_random);

    final updated = _buildRecord(
      namaTanaman: namaTanaman,
      tanggalTanamUtc: _parseDateToUtc(tanggalTanam),
      catatan: catatan,
      clientId: clientId,
      ownerUserId: hasOwner ? owner : uid,
      cloudId: _asInt(existing['cloud_id']),
      syncState: syncStatePendingUpsert,
      updatedAtUtc: _nowUtc(),
      deletedAtUtc: null,
      localRev: currentRev + 1,
      pushAttempted: existing['push_attempted'] == true,
    );

    await _box.put(id, updated);
    _notifyChanged();
  }

  Future<void> deleteSchedule(int id) async {
    final uid = activeUserId;
    await normalizeLegacyEntries(forUserId: uid);

    final raw = _box.get(id);
    if (raw is! Map) return;

    final existing = Map<String, dynamic>.from(raw);
    final owner = existing['owner_user_id']?.toString().trim();
    final hasOwner = owner != null && owner.isNotEmpty;
    if (uid != null) {
      if (owner != uid) {
        return;
      }
    } else if (hasOwner) {
      return;
    }

    final cloudId = _asInt(existing['cloud_id']);
    final pushAttempted = existing['push_attempted'] == true;

    // Jika belum pernah dicoba dikirim ke server, hapus langsung dari Hive
    if (cloudId == null && !pushAttempted) {
      await _box.delete(id);
      _notifyChanged();
      return;
    }

    // Jika sudah punya cloud_id atau pernah dicoba push, tandai tombstone
    final currentRev = _asInt(existing['local_rev']) ?? 1;
    final nowIso = _nowUtc().toIso8601String();
    existing['sync_state'] = syncStatePendingDelete;
    existing['is_synced'] = false;
    existing['deleted_at'] = nowIso;
    existing['updated_at'] = nowIso;
    existing['local_rev'] = currentRev + 1;

    await _box.put(id, existing);
    _notifyChanged();
  }

  // ─── SYNC ENGINE (SINGLE-FLIGHT) ────────────────────────────────────────

  /// Sinkronisasi single-flight: push deletes -> push upserts -> paginated pull.
  /// Pemanggil bersamaan menunggu run aktif dan memicu rerun jika perlu.
  Future<int> syncPendingSchedules() {
    final currentUserId = activeUserId;
    if (_inFlightSync != null) {
      if (_inFlightSyncUserId != currentUserId) {
        invalidateActiveSync();
      } else {
        _needsRerun = true;
        return _inFlightSync!;
      }
    }

    final capturedEpoch = _syncEpoch;
    final future = _runSyncLoop(capturedEpoch, currentUserId);
    _inFlightSync = future;
    _inFlightSyncUserId = currentUserId;
    return future.whenComplete(() {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
        _inFlightSyncUserId = null;
      }
    });
  }

  Future<int> _runSyncLoop(int capturedEpoch, String? initialUserId) async {
    int totalProcessed = 0;
    bool anyChange = false;

    try {
      do {
        if (_syncEpoch != capturedEpoch) {
          break;
        }
        _needsRerun = false;
        final passResult = await _runSingleSyncPass(capturedEpoch);
        totalProcessed += passResult.processedCount;
        if (passResult.mutatedLocal) {
          anyChange = true;
        }
        if (passResult.stoppedByNetworkOrAuth || _syncEpoch != capturedEpoch) {
          break;
        }
      } while (_needsRerun && isOnline && _syncEpoch == capturedEpoch);
    } finally {
      final sameUser =
          initialUserId == null || _isSameActiveUser(initialUserId);
      if (_syncEpoch == capturedEpoch &&
          sameUser &&
          (anyChange || totalProcessed > 0)) {
        _notifyChanged();
      }
    }

    return totalProcessed;
  }

  Future<_SyncPassResult> _runSingleSyncPass(int syncEpoch) async {
    final syncUserId = activeUserId;
    final remote = _remote;
    if (syncUserId == null ||
        remote == null ||
        _isOfflineMode ||
        _syncEpoch != syncEpoch) {
      return const _SyncPassResult();
    }

    await normalizeLegacyEntries(
      forUserId: syncUserId,
      expectedSyncEpoch: syncEpoch,
    );
    if (!_isSyncStillValid(syncUserId, syncEpoch)) {
      return const _SyncPassResult();
    }

    int processed = 0;
    bool mutatedLocal = false;
    bool stoppedByNetworkOrAuth = false;

    // ── STEP 1: PUSH DELETES ─────────────────────────────────────────────
    final deleteKeys = _entriesForUserWithState(
      syncUserId,
      syncStatePendingDelete,
    ).map((e) => e.key).toList();

    for (final key in deleteKeys) {
      if (!_isSyncStillValid(syncUserId, syncEpoch)) {
        return _SyncPassResult(
          processedCount: processed,
          mutatedLocal: mutatedLocal,
        );
      }

      // Baca ulang dari Hive tepat sebelum mengirim agar snapshot tidak basi
      final freshRaw = _box.get(key);
      if (freshRaw is! Map) continue;
      final map = Map<String, dynamic>.from(freshRaw);
      if (map['owner_user_id']?.toString() != syncUserId) continue;
      if (map['sync_state']?.toString() != syncStatePendingDelete) continue;

      final snapshotRev = _asInt(map['local_rev']) ?? 1;
      final cloudId = _asInt(map['cloud_id']);
      final clientId = map['client_id']?.toString();

      try {
        if (cloudId != null) {
          await remote.deleteByCloudId(userId: syncUserId, cloudId: cloudId);
        } else if (clientId != null && clientId.isNotEmpty) {
          if (!_useLegacySchemaForSession) {
            try {
              await remote.deleteByClientId(
                userId: syncUserId,
                clientId: clientId,
              );
            } catch (e) {
              if (_isLegacySchemaError(e)) {
                if (!_isSyncStillValid(syncUserId, syncEpoch)) {
                  return _SyncPassResult(
                    processedCount: processed,
                    mutatedLocal: mutatedLocal,
                  );
                }
                _enableLegacySchemaForSession(syncEpoch);
                await _deleteLegacyFallback(
                  remote,
                  syncUserId,
                  map,
                  key,
                  syncEpoch,
                );
              } else {
                rethrow;
              }
            }
          } else {
            await _deleteLegacyFallback(
              remote,
              syncUserId,
              map,
              key,
              syncEpoch,
            );
          }
        }

        if (!_isSyncStillValid(syncUserId, syncEpoch)) {
          return _SyncPassResult(
            processedCount: processed,
            mutatedLocal: mutatedLocal,
          );
        }

        final currentRaw = _box.get(key);
        if (currentRaw is Map) {
          final currentOwner = currentRaw['owner_user_id']?.toString();
          final currentState = currentRaw['sync_state']?.toString();
          final currentRev = _asInt(currentRaw['local_rev']) ?? 1;
          if (currentOwner == syncUserId &&
              currentState == syncStatePendingDelete &&
              currentRev == snapshotRev) {
            await _box.delete(key);
            mutatedLocal = true;
            processed++;
          } else {
            _markNeedsRerun(syncEpoch);
          }
        }
      } catch (e) {
        if (_isNetworkOrAuthError(e)) {
          AppLogger().warning(
            'PlantingScheduleService',
            'Sync delete terhenti karena jaringan/autentikasi',
            e,
          );
          stoppedByNetworkOrAuth = true;
          break;
        }
        AppLogger().warning(
          'PlantingScheduleService',
          'Gagal hapus jadwal id=$key di server, lanjut item lain',
          e,
        );
      }
    }

    if (stoppedByNetworkOrAuth || !_isSyncStillValid(syncUserId, syncEpoch)) {
      return _SyncPassResult(
        processedCount: processed,
        mutatedLocal: mutatedLocal,
        stoppedByNetworkOrAuth: stoppedByNetworkOrAuth,
      );
    }

    // ── STEP 2: PUSH UPSERTS ─────────────────────────────────────────────
    final upsertKeys = _entriesForUserWithState(
      syncUserId,
      syncStatePendingUpsert,
    ).map((e) => e.key).toList();

    for (final key in upsertKeys) {
      if (!_isSyncStillValid(syncUserId, syncEpoch)) {
        return _SyncPassResult(
          processedCount: processed,
          mutatedLocal: mutatedLocal,
        );
      }

      // Baca ulang dari Hive tepat sebelum mengirim agar penghapusan/edit
      // yang terjadi saat item sebelumnya dikirim tidak tertimpa/dihidupkan lagi.
      final freshRaw = _box.get(key);
      if (freshRaw is! Map) continue;
      final map = Map<String, dynamic>.from(freshRaw);
      if (map['owner_user_id']?.toString() != syncUserId) continue;
      final freshState = map['sync_state']?.toString();
      if (freshState != syncStatePendingUpsert) {
        if (freshState == syncStatePendingDelete) {
          _markNeedsRerun(syncEpoch);
        }
        continue;
      }

      final snapshotRev = _asInt(map['local_rev']) ?? 1;
      final cloudId = _asInt(map['cloud_id']);
      final clientId = map['client_id']?.toString() ?? generateUuidV4(_random);
      final namaTanaman = map['nama_tanaman']?.toString() ?? 'Tanpa Nama';
      final tanggalUtc = _parseDateToUtc(map['tanggal_tanam']);
      final catatan = map['catatan']?.toString();
      final localUpdatedAt = _tryParseUtc(map['updated_at']) ?? _nowUtc();
      final wasPushAttemptedBefore = map['push_attempted'] == true;

      // Tandai push_attempted = true sebelum memanggil server (tanpa ubah local_rev)
      if (!wasPushAttemptedBefore) {
        if (!_isSyncStillValid(syncUserId, syncEpoch)) {
          return _SyncPassResult(
            processedCount: processed,
            mutatedLocal: mutatedLocal,
          );
        }
        final currentRaw = _box.get(key);
        if (currentRaw is Map &&
            currentRaw['owner_user_id']?.toString() == syncUserId &&
            currentRaw['sync_state']?.toString() == syncStatePendingUpsert &&
            (_asInt(currentRaw['local_rev']) ?? 1) == snapshotRev) {
          final marked = Map<String, dynamic>.from(currentRaw);
          marked['push_attempted'] = true;
          await _box.put(key, marked);
        } else {
          continue;
        }
      }

      try {
        if (cloudId != null) {
          final outcome = await _pushUpdateWithConflictCheck(
            remote: remote,
            syncUserId: syncUserId,
            syncEpoch: syncEpoch,
            key: key,
            snapshotRev: snapshotRev,
            cloudId: cloudId,
            clientId: clientId,
            namaTanaman: namaTanaman,
            tanggalUtc: tanggalUtc,
            catatan: catatan,
            localUpdatedAt: localUpdatedAt,
          );
          if (outcome.mutatedLocal) mutatedLocal = true;
          if (outcome.processed) processed++;
        } else {
          final returnedRow = await _pushInsertWithFallback(
            remote: remote,
            syncUserId: syncUserId,
            syncEpoch: syncEpoch,
            localKey: key,
            wasPushAttemptedBefore: wasPushAttemptedBefore,
            clientId: clientId,
            namaTanaman: namaTanaman,
            tanggalUtc: tanggalUtc,
            catatan: catatan,
            localUpdatedAt: localUpdatedAt,
          );
          final returnedCloudId = _asInt(returnedRow['id']);

          if (!_isSyncStillValid(syncUserId, syncEpoch)) {
            return _SyncPassResult(
              processedCount: processed,
              mutatedLocal: mutatedLocal,
            );
          }

          final currentRaw = _box.get(key);
          if (currentRaw is Map) {
            final current = Map<String, dynamic>.from(currentRaw);
            if (current['owner_user_id']?.toString() != syncUserId) {
              continue;
            }
            final currentRev = _asInt(current['local_rev']) ?? 1;
            if (currentRev != snapshotRev) {
              // User mengubah atau menghapus saat sync berjalan:
              // simpan cloud_id agar pass berikutnya bisa update/delete tanpa duplikat,
              // tapi JANGAN tandai synced.
              if (returnedCloudId != null) {
                current['cloud_id'] = returnedCloudId;
                current['push_attempted'] = true;
                await _box.put(key, current);
                mutatedLocal = true;
              }
              _markNeedsRerun(syncEpoch);
            } else {
              current['cloud_id'] = returnedCloudId;
              current['sync_state'] = syncStateSynced;
              current['is_synced'] = true;
              current['push_attempted'] = true;
              final serverUpdatedAt = _tryParseUtc(returnedRow['updated_at']);
              if (serverUpdatedAt != null) {
                current['updated_at'] = serverUpdatedAt.toIso8601String();
              }
              await _box.put(key, current);
              mutatedLocal = true;
              processed++;
            }
          }
        }
      } catch (e) {
        if (_isNetworkOrAuthError(e)) {
          AppLogger().warning(
            'PlantingScheduleService',
            'Sync upsert terhenti karena jaringan/autentikasi',
            e,
          );
          stoppedByNetworkOrAuth = true;
          break;
        }
        AppLogger().warning(
          'PlantingScheduleService',
          'Gagal sinkron jadwal id=$key, lanjut item lain',
          e,
        );
      }
    }

    if (stoppedByNetworkOrAuth || !_isSyncStillValid(syncUserId, syncEpoch)) {
      return _SyncPassResult(
        processedCount: processed,
        mutatedLocal: mutatedLocal,
        stoppedByNetworkOrAuth: stoppedByNetworkOrAuth,
      );
    }

    // ── STEP 3: PAGINATED PULL FROM SERVER ───────────────────────────────
    try {
      final serverRows = await _pullAllServerRows(remote, syncUserId, syncEpoch);
      if (!_isSyncStillValid(syncUserId, syncEpoch)) {
        return _SyncPassResult(
          processedCount: processed,
          mutatedLocal: mutatedLocal,
        );
      }

      final pullMutated =
          await _applyServerPull(syncUserId, serverRows, syncEpoch);
      if (pullMutated) {
        mutatedLocal = true;
      }
    } catch (e) {
      if (_isNetworkOrAuthError(e)) {
        stoppedByNetworkOrAuth = true;
      }
      AppLogger().warning(
        'PlantingScheduleService',
        'Gagal menarik jadwal dari server',
        e,
      );
    }

    return _SyncPassResult(
      processedCount: processed,
      mutatedLocal: mutatedLocal,
      stoppedByNetworkOrAuth: stoppedByNetworkOrAuth,
    );
  }

  Set<int> _boundCloudIdsForUser(String userId, {int? excludeKey}) {
    final bound = <int>{};
    for (final entry in _box.toMap().entries) {
      if (entry.key == excludeKey) continue;
      if (entry.value is! Map) continue;
      final map = entry.value as Map;
      if (map['owner_user_id']?.toString() != userId) continue;
      final cid = _asInt(map['cloud_id']);
      if (cid != null) {
        bound.add(cid);
      }
    }
    return bound;
  }

  Future<Map<String, dynamic>?> _findUnboundLegacyMatch({
    required PlantingScheduleRemoteDataSource remote,
    required String syncUserId,
    required int excludeKey,
    required String plantName,
    required String plantingDate,
    required String? notes,
  }) async {
    final candidates = await remote.findLegacyMatches(
      userId: syncUserId,
      plantName: plantName,
      plantingDate: plantingDate,
      notes: notes,
    );
    if (candidates.isEmpty) return null;

    final boundCloudIds = _boundCloudIdsForUser(
      syncUserId,
      excludeKey: excludeKey,
    );
    for (final candidate in candidates) {
      final candidateId = _asInt(candidate['id']);
      if (candidateId != null && !boundCloudIds.contains(candidateId)) {
        return candidate;
      }
    }
    return null;
  }

  Future<void> _deleteLegacyFallback(
    PlantingScheduleRemoteDataSource remote,
    String syncUserId,
    Map<String, dynamic> map,
    int localKey,
    int syncEpoch,
  ) async {
    if (!_isSyncStillValid(syncUserId, syncEpoch)) return;
    final namaTanaman = map['nama_tanaman']?.toString() ?? 'Tanpa Nama';
    final localDate = _formatLocalDateOnly(_parseDateToUtc(map['tanggal_tanam']));
    final catatan = map['catatan']?.toString();

    final match = await _findUnboundLegacyMatch(
      remote: remote,
      syncUserId: syncUserId,
      excludeKey: localKey,
      plantName: namaTanaman,
      plantingDate: localDate,
      notes: catatan,
    );
    if (!_isSyncStillValid(syncUserId, syncEpoch)) return;
    final matchedCloudId = _asInt(match?['id']);
    if (matchedCloudId != null) {
      await remote.deleteByCloudId(userId: syncUserId, cloudId: matchedCloudId);
    }
  }

  Future<_UpdateOutcome> _pushUpdateWithConflictCheck({
    required PlantingScheduleRemoteDataSource remote,
    required String syncUserId,
    required int syncEpoch,
    required int key,
    required int snapshotRev,
    required int cloudId,
    required String clientId,
    required String namaTanaman,
    required DateTime tanggalUtc,
    required String? catatan,
    required DateTime localUpdatedAt,
  }) async {
    // Cek status baris di server terlebih dahulu untuk resolusi konflik
    final serverRow = await remote.fetchByCloudId(
      userId: syncUserId,
      cloudId: cloudId,
    );

    if (!_isSyncStillValid(syncUserId, syncEpoch)) {
      return const _UpdateOutcome();
    }

    // Jika baris sudah dihapus di server, JANGAN dihidupkan kembali (no resurrection)
    if (serverRow == null) {
      final currentRaw = _box.get(key);
      if (currentRaw is Map &&
          currentRaw['owner_user_id']?.toString() == syncUserId &&
          (_asInt(currentRaw['local_rev']) ?? 1) == snapshotRev) {
        await _box.delete(key);
        return const _UpdateOutcome(mutatedLocal: true, processed: true);
      }
      _markNeedsRerun(syncEpoch);
      return const _UpdateOutcome();
    }

    // Bandingkan updated_at: terbaru menang (LWW)
    final serverUpdatedAt = _tryParseUtc(serverRow['updated_at']);
    if (serverUpdatedAt != null && serverUpdatedAt.isAfter(localUpdatedAt)) {
      final currentRaw = _box.get(key);
      if (currentRaw is Map &&
          currentRaw['owner_user_id']?.toString() == syncUserId &&
          (_asInt(currentRaw['local_rev']) ?? 1) == snapshotRev) {
        final merged = _mergeServerRowIntoLocal(
          serverRow: serverRow,
          existingLocal: Map<String, dynamic>.from(currentRaw),
          ownerUserId: syncUserId,
        );
        await _box.put(key, merged);
        return const _UpdateOutcome(mutatedLocal: true, processed: true);
      }
      _markNeedsRerun(syncEpoch);
      return const _UpdateOutcome();
    }

    // Lokal lebih baru (atau sama) -> kirim pembaruan ke server
    Map<String, dynamic> updatedServerRow;
    if (!_useLegacySchemaForSession) {
      try {
        updatedServerRow = await remote.updateByCloudId(
          userId: syncUserId,
          cloudId: cloudId,
          payload: _modernPayload(
            userId: syncUserId,
            clientId: clientId,
            namaTanaman: namaTanaman,
            tanggalUtc: tanggalUtc,
            catatan: catatan,
            updatedAtUtc: localUpdatedAt,
            includeUserId: false,
          ),
        );
      } catch (e) {
        if (_isLegacySchemaError(e)) {
          if (!_isSyncStillValid(syncUserId, syncEpoch)) {
            return const _UpdateOutcome();
          }
          _enableLegacySchemaForSession(syncEpoch);
          updatedServerRow = await remote.updateByCloudId(
            userId: syncUserId,
            cloudId: cloudId,
            payload: _legacyPayload(
              userId: syncUserId,
              namaTanaman: namaTanaman,
              tanggalUtc: tanggalUtc,
              catatan: catatan,
              includeUserId: false,
            ),
          );
        } else {
          rethrow;
        }
      }
    } else {
      updatedServerRow = await remote.updateByCloudId(
        userId: syncUserId,
        cloudId: cloudId,
        payload: _legacyPayload(
          userId: syncUserId,
          namaTanaman: namaTanaman,
          tanggalUtc: tanggalUtc,
          catatan: catatan,
          includeUserId: false,
        ),
      );
    }

    if (!_isSyncStillValid(syncUserId, syncEpoch)) {
      return const _UpdateOutcome();
    }

    final currentRaw = _box.get(key);
    if (currentRaw is Map) {
      final current = Map<String, dynamic>.from(currentRaw);
      if (current['owner_user_id']?.toString() != syncUserId) {
        return const _UpdateOutcome();
      }
      final currentRev = _asInt(current['local_rev']) ?? 1;
      if (currentRev != snapshotRev) {
        _markNeedsRerun(syncEpoch);
        return const _UpdateOutcome();
      }
      current['sync_state'] = syncStateSynced;
      current['is_synced'] = true;
      current['push_attempted'] = true;
      final newServerUpdated = _tryParseUtc(updatedServerRow['updated_at']);
      if (newServerUpdated != null) {
        current['updated_at'] = newServerUpdated.toIso8601String();
      }
      await _box.put(key, current);
      return const _UpdateOutcome(mutatedLocal: true, processed: true);
    }

    return const _UpdateOutcome();
  }

  Future<Map<String, dynamic>> _pushInsertWithFallback({
    required PlantingScheduleRemoteDataSource remote,
    required String syncUserId,
    required int syncEpoch,
    required int localKey,
    required bool wasPushAttemptedBefore,
    required String clientId,
    required String namaTanaman,
    required DateTime tanggalUtc,
    required String? catatan,
    required DateTime localUpdatedAt,
  }) async {
    if (!_useLegacySchemaForSession) {
      try {
        return await remote.upsertModern(
          _modernPayload(
            userId: syncUserId,
            clientId: clientId,
            namaTanaman: namaTanaman,
            tanggalUtc: tanggalUtc,
            catatan: catatan,
            updatedAtUtc: localUpdatedAt,
            includeUserId: true,
          ),
        );
      } catch (e) {
        if (_isLegacySchemaError(e)) {
          if (!_isSyncStillValid(syncUserId, syncEpoch)) {
            return const <String, dynamic>{};
          }
          _enableLegacySchemaForSession(syncEpoch);
        } else {
          rethrow;
        }
      }
    }

    if (!_isSyncStillValid(syncUserId, syncEpoch)) {
      return const <String, dynamic>{};
    }

    // Mode legacy: hanya cari kandidat yang belum terikat saat retry (push_attempted sudah true sebelumnya)
    // agar dua jadwal berbeda di hari yang sama tidak saling menimpa menjadi satu cloud_id.
    if (wasPushAttemptedBefore) {
      final localDate = _formatLocalDateOnly(tanggalUtc);
      final existingMatch = await _findUnboundLegacyMatch(
        remote: remote,
        syncUserId: syncUserId,
        excludeKey: localKey,
        plantName: namaTanaman,
        plantingDate: localDate,
        notes: catatan,
      );
      if (!_isSyncStillValid(syncUserId, syncEpoch)) {
        return const <String, dynamic>{};
      }
      if (existingMatch != null) {
        return existingMatch;
      }
    }

    return remote.insertLegacy(
      _legacyPayload(
        userId: syncUserId,
        namaTanaman: namaTanaman,
        tanggalUtc: tanggalUtc,
        catatan: catatan,
        includeUserId: true,
      ),
    );
  }

  Map<String, dynamic> _modernPayload({
    required String userId,
    required String clientId,
    required String namaTanaman,
    required DateTime tanggalUtc,
    required String? catatan,
    required DateTime updatedAtUtc,
    required bool includeUserId,
  }) {
    final payload = <String, dynamic>{
      'plant_name': namaTanaman,
      'planting_date': _formatLocalDateOnly(tanggalUtc),
      'scheduled_at': tanggalUtc.toUtc().toIso8601String(),
      'notes': catatan,
      'client_id': clientId,
      'updated_at': updatedAtUtc.toUtc().toIso8601String(),
    };
    if (includeUserId) {
      payload['user_id'] = userId;
    }
    return payload;
  }

  Map<String, dynamic> _legacyPayload({
    required String userId,
    required String namaTanaman,
    required DateTime tanggalUtc,
    required String? catatan,
    required bool includeUserId,
  }) {
    final payload = <String, dynamic>{
      'plant_name': namaTanaman,
      'planting_date': _formatLocalDateOnly(tanggalUtc),
      'notes': catatan,
    };
    if (includeUserId) {
      payload['user_id'] = userId;
    }
    return payload;
  }

  /// Paginasi penuh untuk menangani batas 1000 baris Supabase sebelum
  /// menghapus baris lokal `synced` yang sudah tidak ada di server.
  Future<List<Map<String, dynamic>>> _pullAllServerRows(
    PlantingScheduleRemoteDataSource remote,
    String syncUserId,
    int syncEpoch,
  ) async {
    final allRows = <Map<String, dynamic>>[];
    int offset = 0;

    while (true) {
      if (!_isSyncStillValid(syncUserId, syncEpoch)) {
        return allRows;
      }
      final page = await remote.fetchPage(
        userId: syncUserId,
        from: offset,
        to: offset + _pageSize - 1,
      );
      allRows.addAll(page);
      if (page.length < _pageSize) {
        break;
      }
      offset += _pageSize;
    }

    return allRows;
  }

  Future<bool> _applyServerPull(
    String syncUserId,
    List<Map<String, dynamic>> serverRows,
    int syncEpoch,
  ) async {
    bool mutated = false;

    final localByCloudId = <int, MapEntry<int, Map<String, dynamic>>>{};
    final localByClientId = <String, MapEntry<int, Map<String, dynamic>>>{};

    for (final entry in _box.toMap().entries) {
      if (entry.key is! int || entry.value is! Map) continue;
      final map = Map<String, dynamic>.from(entry.value as Map);
      if (map['owner_user_id']?.toString() != syncUserId) continue;

      final key = entry.key as int;
      final cloudId = _asInt(map['cloud_id']);
      final clientId = map['client_id']?.toString();
      if (cloudId != null) {
        localByCloudId[cloudId] = MapEntry(key, map);
      }
      if (clientId != null && clientId.isNotEmpty) {
        localByClientId[clientId] = MapEntry(key, map);
      }
    }

    final serverCloudIds = <int>{};

    for (final serverRow in serverRows) {
      if (!_isSyncStillValid(syncUserId, syncEpoch)) return mutated;

      final serverCloudId = _asInt(serverRow['id']);
      if (serverCloudId == null) continue;
      serverCloudIds.add(serverCloudId);

      final serverClientId = serverRow['client_id']?.toString();
      final match = localByCloudId[serverCloudId] ??
          (serverClientId != null ? localByClientId[serverClientId] : null);

      if (match == null) {
        if (!_isSyncStillValid(syncUserId, syncEpoch)) return mutated;
        final newRecord = _mergeServerRowIntoLocal(
          serverRow: serverRow,
          existingLocal: null,
          ownerUserId: syncUserId,
        );
        await _box.add(newRecord);
        mutated = true;
      } else {
        final snapshotRev = _asInt(match.value['local_rev']) ?? 1;
        final existingState = match.value['sync_state']?.toString();
        // JANGAN pernah menimpa entri pending_*
        if (existingState != syncStateSynced) {
          continue;
        }

        // Baca ulang tepat sebelum put agar edit/hapus user di tengah pull tidak tertimpa
        if (!_isSyncStillValid(syncUserId, syncEpoch)) return mutated;
        final freshRaw = _box.get(match.key);
        if (freshRaw is! Map) {
          _markNeedsRerun(syncEpoch);
          continue;
        }
        final fresh = Map<String, dynamic>.from(freshRaw);
        final freshOwner = fresh['owner_user_id']?.toString();
        final freshRev = _asInt(fresh['local_rev']) ?? 1;
        final freshState = fresh['sync_state']?.toString();
        if (freshOwner != syncUserId ||
            freshRev != snapshotRev ||
            freshState != syncStateSynced) {
          _markNeedsRerun(syncEpoch);
          continue;
        }

        final updatedRecord = _mergeServerRowIntoLocal(
          serverRow: serverRow,
          existingLocal: fresh,
          ownerUserId: syncUserId,
        );
        await _box.put(match.key, updatedRecord);
        mutated = true;
      }
    }

    // Hapus baris lokal `synced` milik akun ini yang tidak lagi ada di server
    final pruneCandidates = <(int, int)>[];
    for (final entry in _box.toMap().entries) {
      if (entry.key is! int || entry.value is! Map) continue;
      final map = entry.value as Map;
      if (map['owner_user_id']?.toString() != syncUserId) continue;
      if (map['sync_state'] != syncStateSynced) continue;

      final cloudId = _asInt(map['cloud_id']);
      if (cloudId != null && !serverCloudIds.contains(cloudId)) {
        pruneCandidates.add((entry.key as int, _asInt(map['local_rev']) ?? 1));
      }
    }

    for (final (key, snapshotRev) in pruneCandidates) {
      if (!_isSyncStillValid(syncUserId, syncEpoch)) return mutated;

      // Baca ulang tepat sebelum delete agar perubahan user di tengah pull tidak terhapus
      final freshRaw = _box.get(key);
      if (freshRaw is! Map) {
        _markNeedsRerun(syncEpoch);
        continue;
      }
      final fresh = Map<String, dynamic>.from(freshRaw);
      final freshOwner = fresh['owner_user_id']?.toString();
      final freshRev = _asInt(fresh['local_rev']) ?? 1;
      final freshState = fresh['sync_state']?.toString();
      if (freshOwner != syncUserId ||
          freshRev != snapshotRev ||
          freshState != syncStateSynced) {
        _markNeedsRerun(syncEpoch);
        continue;
      }

      await _box.delete(key);
      mutated = true;
    }

    return mutated;
  }

  Map<String, dynamic> _mergeServerRowIntoLocal({
    required Map<String, dynamic> serverRow,
    required Map<String, dynamic>? existingLocal,
    required String ownerUserId,
  }) {
    final serverCloudId = _asInt(serverRow['id']);
    final serverClientId = serverRow['client_id']?.toString();
    final existingClientId = existingLocal?['client_id']?.toString();
    final effectiveClientId = (serverClientId != null && serverClientId.isNotEmpty)
        ? serverClientId
        : (existingClientId != null && existingClientId.isNotEmpty)
            ? existingClientId
            : generateUuidV4(_random);

    final tanggalUtc = _resolveServerTanggalUtc(serverRow, existingLocal);
    final updatedAtUtc =
        _tryParseUtc(serverRow['updated_at']) ??
            _tryParseUtc(existingLocal?['updated_at']) ??
            _nowUtc();
    final existingRev = _asInt(existingLocal?['local_rev']) ?? 1;

    return _buildRecord(
      namaTanaman: serverRow['plant_name']?.toString() ?? 'Tanpa Nama',
      tanggalTanamUtc: tanggalUtc,
      catatan: serverRow['notes']?.toString(),
      clientId: effectiveClientId,
      ownerUserId: ownerUserId,
      cloudId: serverCloudId,
      syncState: syncStateSynced,
      updatedAtUtc: updatedAtUtc,
      deletedAtUtc: null,
      localRev: existingRev,
      pushAttempted: true,
    );
  }

  /// Resolusi waktu jadwal dari baris server:
  /// - Jika `scheduled_at` tersedia, pakai langsung (UTC).
  /// - Jika hanya `planting_date` (skema legacy), pertahankan jam & menit dari data lokal jika ada.
  DateTime _resolveServerTanggalUtc(
    Map<String, dynamic> serverRow,
    Map<String, dynamic>? existingLocal,
  ) {
    final scheduledAt = _tryParseUtc(serverRow['scheduled_at']);
    if (scheduledAt != null) {
      return scheduledAt;
    }

    final plantingDateRaw = serverRow['planting_date']?.toString().trim() ?? '';
    final dateOnlyMatch =
        RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(plantingDateRaw);
    if (dateOnlyMatch != null) {
      final year = int.parse(dateOnlyMatch.group(1)!);
      final month = int.parse(dateOnlyMatch.group(2)!);
      final day = int.parse(dateOnlyMatch.group(3)!);

      int hour = 0;
      int minute = 0;
      if (existingLocal != null && existingLocal['tanggal_tanam'] != null) {
        final existingLocalWall =
            toLocalWallTime(_parseDateToUtc(existingLocal['tanggal_tanam']));
        hour = existingLocalWall.hour;
        minute = existingLocalWall.minute;
      }
      return fromLocalWallTime(year, month, day, hour, minute);
    }

    return _parseDateToUtc(plantingDateRaw);
  }

  List<MapEntry<int, Map<String, dynamic>>> _entriesForUserWithState(
    String userId,
    String targetState,
  ) {
    final result = <MapEntry<int, Map<String, dynamic>>>[];
    for (final entry in _box.toMap().entries) {
      if (entry.key is! int || entry.value is! Map) continue;
      final map = Map<String, dynamic>.from(entry.value as Map);
      if (map['owner_user_id']?.toString() != userId) continue;
      if (map['sync_state']?.toString() != targetState) continue;
      result.add(MapEntry(entry.key as int, map));
    }
    return result;
  }

  bool _isSameActiveUser(String syncUserId) => activeUserId == syncUserId;

  bool _isSyncStillValid(String syncUserId, int syncEpoch) =>
      _syncEpoch == syncEpoch && _isSameActiveUser(syncUserId);

  static bool _isLegacySchemaError(Object error) {
    if (error is PostgrestException) {
      final code = error.code?.toUpperCase() ?? '';
      if (code == 'PGRST204' || code == '42703' || code == '42P10') {
        return true;
      }
    }
    final msg = error.toString().toUpperCase();
    return msg.contains('PGRST204') ||
        msg.contains('42703') ||
        msg.contains('42P10');
  }

  static bool _isNetworkOrAuthError(Object error) {
    if (error is SocketException ||
        error is TimeoutException ||
        error is HandshakeException ||
        error is HttpException ||
        error is http.ClientException ||
        error is SecurityNetworkException ||
        error is AuthException) {
      return true;
    }
    if (error is PostgrestException) {
      final code = error.code ?? '';
      if (code == '401' || code == '403' || code == 'PGRST301') {
        return true;
      }
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('socketexception') ||
        msg.contains('failed host lookup') ||
        msg.contains('connection refused') ||
        msg.contains('network is unreachable') ||
        msg.contains('clientexception') ||
        msg.contains('securitynetworkexception') ||
        msg.contains('timeout') ||
        msg.contains('jwt') ||
        msg.contains('unauthorized');
  }

  void dispose() {
    if (!_changesController.isClosed) {
      _changesController.close();
    }
  }
}

class _SyncPassResult {
  final int processedCount;
  final bool mutatedLocal;
  final bool stoppedByNetworkOrAuth;

  const _SyncPassResult({
    this.processedCount = 0,
    this.mutatedLocal = false,
    this.stoppedByNetworkOrAuth = false,
  });
}

class _UpdateOutcome {
  final bool mutatedLocal;
  final bool processed;

  const _UpdateOutcome({
    this.mutatedLocal = false,
    this.processed = false,
  });
}
