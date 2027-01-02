import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:agrinova/data/models/notification_settings.dart';

import 'package:agrinova/data/models/chat_session.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/secure_storage_config.dart';

/// Thrown when Hive box files already exist on disk, but the Hive encryption
/// key is missing (or unreadable/malformed) in secure storage after retries.
///
/// Local data and secure storage are NOT modified automatically; the UI must
/// ask the user whether to retry or explicitly reset local data.
class CacheEncryptionKeyMissingException implements Exception {
  const CacheEncryptionKeyMissingException([
    this.message =
        'Kunci enkripsi penyimpanan lokal tidak ditemukan meskipun data lokal masih ada di perangkat.',
  ]);

  final String message;

  @override
  String toString() => 'CacheEncryptionKeyMissingException: $message';
}

/// Callback signature used to open a Hive box (injectable for testing).
typedef HiveBoxOpener = Future<Box<dynamic>> Function(
  String name, {
  required HiveCipher encryptionCipher,
});

/// Service for caching API data locally using Hive
/// Supports offline-first approach: load cache first, then fetch API
class CacheService {
  static final CacheService _instance = CacheService._internal();
  factory CacheService() => _instance;
  CacheService._internal();

  @visibleForTesting
  CacheService.forTesting();

  // Profile update stream
  final _profileUpdateController =
      StreamController<Map<String, String?>>.broadcast();
  Stream<Map<String, String?>> get profileUpdateStream =>
      _profileUpdateController.stream;

  // Subscription update stream
  final _subscriptionUpdateController =
      StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get subscriptionUpdateStream =>
      _subscriptionUpdateController.stream;

  // Encryption key name in FlutterSecureStorage
  static const String _encryptionKeyName = 'hive_encryption_key';

  // Box names
  static const String _weatherBoxName = 'weatherCache';
  static const String _tipsBoxName = 'tipsCache';
  static const String _pestsBoxName = 'pestsCache';
  static const String _drugsBoxName = 'drugsCache';
  static const String _locationBoxName = 'locationCache';
  static const String _settingsBoxName = 'settingsCache';
  static const String _notificationHistoryBoxName = 'notificationHistory';
  static const String _chatSessionsBoxName = 'chatSessionsCache';
  static const String _plantingScheduleBoxName = 'plantingSchedule';
  static const List<String> _allBoxNames = [
    _weatherBoxName,
    _tipsBoxName,
    _pestsBoxName,
    _drugsBoxName,
    _locationBoxName,
    _settingsBoxName,
    _plantingScheduleBoxName,
    _notificationHistoryBoxName,
    _chatSessionsBoxName,
  ];

  /// Boxes required by the periodic background weather check task.
  /// Intentionally excludes unrelated user boxes such as plantingSchedule
  /// and chatSessionsCache.
  static const List<String> weatherBackgroundBoxNames = [
    _weatherBoxName,
    _settingsBoxName,
    _notificationHistoryBoxName,
  ];

  /// TTL cache lokasi GPS (24 jam) untuk minimasi privasi (MASVS-PRIVACY-1 / MASWE-0112).
  static const Duration locationCacheTtl = Duration(hours: 24);

  static Future<Box<dynamic>> _defaultOpenBox(
    String name, {
    required HiveCipher encryptionCipher,
  }) {
    return Hive.openBox(name, encryptionCipher: encryptionCipher);
  }

  static Future<Box<dynamic>> _defaultBackgroundOpenBox(
    String name, {
    required HiveCipher encryptionCipher,
  }) {
    final completer = Completer<Box<dynamic>>();
    runZonedGuarded(
      () async {
        try {
          final box = await Hive.openBox(
            name,
            encryptionCipher: encryptionCipher,
            crashRecovery: false,
          );
          if (!completer.isCompleted) {
            completer.complete(box);
          }
        } catch (e, st) {
          if (!completer.isCompleted) {
            completer.completeError(e, st);
          }
        }
      },
      (error, stack) {
        // Hive 2.2.3 leaks an unawaited internal completer.completeError and
        // unawaited newBox?.close() when openBox fails with crashRecovery: false.
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    return completer.future;
  }

  /// Initialize Hive and open all boxes with encryption
  /// Call this in main() before runApp()
  static Future<void> init([String? path]) {
    return _initInternal(path: path);
  }

  /// Initializes Hive for a background isolate, opening ONLY [boxNames]
  /// with NO destructive box recovery and NO encryption key generation.
  ///
  /// If the encryption key cannot be read or is missing, or if any requested
  /// box fails to open (e.g. locked or corrupted), any boxes already opened
  /// by this call are closed and the error is rethrown without deleting any
  /// files or modifying secure storage.
  ///
  /// Returns the list of box names opened by this call so the caller can close
  /// them in a `finally` block via [closeBoxes].
  static Future<List<String>> initForBackground({
    required List<String> boxNames,
    String? path,
    FlutterSecureStorage? secureStorage,
    int maxKeyReadAttempts = 3,
    Duration retryDelay = const Duration(milliseconds: 150),
    @visibleForTesting HiveBoxOpener? openBox,
  }) async {
    if (path != null) {
      Hive.init(path);
    } else {
      await Hive.initFlutter();
    }

    final storage = secureStorage ?? createHardenedSecureStorage();
    final encryptionKey = await _readExistingEncryptionKey(
      storage,
      maxReadAttempts: maxKeyReadAttempts,
      retryDelay: retryDelay,
    );

    final opener = openBox ?? _defaultBackgroundOpenBox;
    final opened = <String>[];
    try {
      for (final name in boxNames) {
        await opener(
          name,
          encryptionCipher: HiveAesCipher(encryptionKey),
        );
        opened.add(name);
      }
      return opened;
    } catch (_) {
      await closeBoxes(opened);
      rethrow;
    }
  }

  /// Closes each open box in [boxNames] safely.
  static Future<void> closeBoxes(Iterable<String> boxNames) async {
    for (final name in boxNames) {
      try {
        if (Hive.isBoxOpen(name)) {
          await Hive.box(name).close();
        }
      } catch (e) {
        AppLogger().warning(
          'CacheService',
          'Failed closing Hive box "$name"',
          e,
        );
      }
    }
  }

  /// Explicitly deletes all local Hive boxes and the stored encryption key,
  /// then re-initializes storage with a brand-new encryption key.
  ///
  /// MUST ONLY be called after explicit user confirmation on the storage
  /// recovery screen.
  static Future<void> resetLocalDataAndReinit({
    String? path,
    FlutterSecureStorage? secureStorage,
    int maxKeyReadAttempts = 3,
    Duration retryDelay = const Duration(milliseconds: 150),
  }) async {
    if (path != null) {
      Hive.init(path);
    } else {
      await Hive.initFlutter();
    }

    for (final name in _allBoxNames) {
      try {
        if (Hive.isBoxOpen(name)) {
          await Hive.box(name).close();
        }
        await Hive.deleteBoxFromDisk(name, path: path);
      } catch (e) {
        AppLogger().warning(
          'CacheService',
          'Failed deleting box "$name" during explicit local reset',
          e,
        );
      }
    }

    if (path != null && !kIsWeb) {
      final dir = Directory(path);
      if (dir.existsSync()) {
        for (final entity in dir.listSync()) {
          if (entity is File) {
            final lower = entity.path.toLowerCase();
            if (lower.endsWith('.hive') ||
                lower.endsWith('.hivec') ||
                lower.endsWith('.lock')) {
              try {
                entity.deleteSync();
              } catch (_) {}
            }
          }
        }
      }
    }

    final storage = secureStorage ?? createHardenedSecureStorage();
    try {
      await storage.delete(key: _encryptionKeyName);
    } catch (e) {
      AppLogger().warning(
        'CacheService',
        'Failed deleting encryption key during explicit local reset',
        e,
      );
    }

    await _initInternal(
      path: path,
      secureStorage: storage,
      maxKeyReadAttempts: maxKeyReadAttempts,
      retryDelay: retryDelay,
    );
  }

  @visibleForTesting
  static Future<void> initForTesting({
    String? path,
    required FlutterSecureStorage secureStorage,
    int maxKeyReadAttempts = 3,
    Duration retryDelay = Duration.zero,
    HiveBoxOpener? openBox,
  }) {
    return _initInternal(
      path: path,
      secureStorage: secureStorage,
      maxKeyReadAttempts: maxKeyReadAttempts,
      retryDelay: retryDelay,
      openBox: openBox,
    );
  }

  static Future<void> _initInternal({
    String? path,
    FlutterSecureStorage? secureStorage,
    int maxKeyReadAttempts = 3,
    Duration retryDelay = const Duration(milliseconds: 150),
    HiveBoxOpener? openBox,
  }) async {
    if (path != null) {
      Hive.init(path);
    } else {
      await Hive.initFlutter();
    }

    final storage = secureStorage ?? createHardenedSecureStorage();
    final encryptionKey = await resolveOrRecoverEncryptionKey(
      storage,
      path: path,
      maxReadAttempts: maxKeyReadAttempts,
      retryDelay: retryDelay,
    );

    await _openAllBoxes(encryptionKey, openBox: openBox);
  }

  static Future<void> _openAllBoxes(
    List<int> encryptionKey, {
    HiveBoxOpener? openBox,
  }) async {
    for (final name in _allBoxNames) {
      await _openBoxSafely(name, encryptionKey, openBox: openBox);
    }
  }

  /// Returns `true` ONLY when [error] clearly indicates decryption failure or
  /// corrupted Hive box data — never for file locks, [FileSystemException],
  /// [PathAccessException], [OSError], or Hive lifecycle/init errors.
  @visibleForTesting
  static bool isBoxCorruptionOrDecryptionError(Object error) {
    if (error is FileSystemException || error is OSError) {
      return false;
    }
    if (error is RangeError || error is FormatException) {
      return true;
    }
    if (error is HiveError) {
      final msg = error.message.toLowerCase();
      if (msg.contains('already open') ||
          msg.contains('lock') ||
          msg.contains('initialize hive') ||
          msg.contains('already been closed')) {
        return false;
      }
      return msg.contains('corrupt') ||
          msg.contains('checksum') ||
          msg.contains('unexpected eof') ||
          msg.contains('decrypt') ||
          msg.contains('cipher') ||
          msg.contains('frame') ||
          msg.contains('padding');
    }
    return false;
  }

  /// Opens a single encrypted Hive box in the main isolate.
  /// If and only if THIS specific box is proven undecryptable or corrupted,
  /// deletes ONLY this box from disk and recreates it—never deleting other
  /// boxes and never deleting on I/O, lock, or OS errors.
  static Future<void> _openBoxSafely(
    String name,
    List<int> encryptionKey, {
    HiveBoxOpener? openBox,
  }) async {
    final opener = openBox ?? _defaultOpenBox;
    try {
      await opener(
        name,
        encryptionCipher: HiveAesCipher(encryptionKey),
      );
    } catch (e) {
      if (!isBoxCorruptionOrDecryptionError(e)) {
        rethrow;
      }

      AppLogger().warning(
        'CacheService',
        'Hive box "$name" undecryptable or corrupted, resetting only this box',
        e,
      );
      if (Hive.isBoxOpen(name)) {
        await Hive.box(name).close();
      }
      await Hive.deleteBoxFromDisk(name);
      await opener(
        name,
        encryptionCipher: HiveAesCipher(encryptionKey),
      );
    }
  }

  /// Checks whether any Hive box files already exist on disk.
  @visibleForTesting
  static Future<bool> hasExistingHiveBoxFiles({String? path}) async {
    if (kIsWeb) return false;

    for (final name in _allBoxNames) {
      try {
        if (await Hive.boxExists(name, path: path)) {
          return true;
        }
      } catch (_) {}
    }

    if (path != null) {
      try {
        final dir = Directory(path);
        if (dir.existsSync()) {
          for (final entity in dir.listSync()) {
            if (entity is File) {
              final lower = entity.path.toLowerCase();
              if (lower.endsWith('.hive') || lower.endsWith('.hivec')) {
                return true;
              }
            }
          }
        }
      } catch (_) {}
    }

    return false;
  }

  /// Reads an existing valid 32-byte encryption key from [secureStorage]
  /// without ever generating a new key or mutating secure storage.
  /// Used by background isolates.
  static Future<List<int>> _readExistingEncryptionKey(
    FlutterSecureStorage secureStorage, {
    int maxReadAttempts = 3,
    Duration retryDelay = const Duration(milliseconds: 150),
  }) async {
    PlatformException? lastReadError;

    for (var attempt = 1; attempt <= maxReadAttempts; attempt++) {
      try {
        final keyString = await secureStorage.read(key: _encryptionKeyName);
        lastReadError = null;
        if (keyString != null && keyString.isNotEmpty) {
          try {
            final decoded = base64Url.decode(keyString);
            if (decoded.length == 32) {
              return decoded;
            }
          } on FormatException {
            // Fall through to retry / throw without deleting or regenerating.
          }
        }
        if (attempt < maxReadAttempts && retryDelay > Duration.zero) {
          await Future<void>.delayed(retryDelay * attempt);
        }
      } on PlatformException catch (e) {
        lastReadError = e;
        AppLogger().warning(
          'CacheService',
          'Background SecureStorage read failed (attempt $attempt/$maxReadAttempts)',
          e,
        );
        if (attempt < maxReadAttempts && retryDelay > Duration.zero) {
          await Future<void>.delayed(retryDelay * attempt);
        }
      }
    }

    if (lastReadError != null) {
      throw lastReadError;
    }

    throw const CacheEncryptionKeyMissingException(
      'Kunci enkripsi tidak tersedia untuk background task.',
    );
  }

  /// Reads the existing Hive encryption key from [secureStorage], retrying on
  /// transient [PlatformException] failures without ever deleting stored keys
  /// or local Hive data.
  ///
  /// A new encryption key is generated ONLY when the key does not exist in
  /// secure storage AND no Hive box files exist on disk yet. If Hive box files
  /// already exist on disk while the key is missing, retries up to
  /// [maxReadAttempts] and then throws [CacheEncryptionKeyMissingException]
  /// without modifying secure storage or deleting local data.
  @visibleForTesting
  static Future<List<int>> resolveOrRecoverEncryptionKey(
    FlutterSecureStorage secureStorage, {
    String? path,
    bool? hasExistingHiveFiles,
    int maxReadAttempts = 3,
    Duration retryDelay = const Duration(milliseconds: 150),
  }) async {
    String? keyString;
    PlatformException? lastReadError;
    bool? existingBoxes = hasExistingHiveFiles;
    var hasInvalidKeyFormat = false;

    for (var attempt = 1; attempt <= maxReadAttempts; attempt++) {
      try {
        keyString = await secureStorage.read(key: _encryptionKeyName);
        lastReadError = null;
      } on PlatformException catch (e) {
        lastReadError = e;
        AppLogger().warning(
          'CacheService',
          'SecureStorage read failed (attempt $attempt/$maxReadAttempts)',
          e,
        );
        if (attempt < maxReadAttempts && retryDelay > Duration.zero) {
          await Future<void>.delayed(retryDelay * attempt);
        }
        continue;
      }

      if (keyString != null && keyString.isNotEmpty) {
        try {
          final decoded = base64Url.decode(keyString);
          if (decoded.length == 32) {
            return decoded;
          }
          hasInvalidKeyFormat = true;
          AppLogger().warning(
            'CacheService',
            'Invalid Hive key length (${decoded.length})',
          );
        } on FormatException catch (e) {
          hasInvalidKeyFormat = true;
          AppLogger().warning(
            'CacheService',
            'Invalid Hive key format',
            e,
          );
        }
      }

      existingBoxes ??= await hasExistingHiveBoxFiles(path: path);
      if (!existingBoxes) {
        // Fresh install (no Hive files on disk yet): safe to create a new key.
        break;
      }

      // Hive box files already exist on disk while the key is missing/invalid:
      // retry reading before surfacing CacheEncryptionKeyMissingException.
      AppLogger().warning(
        'CacheService',
        'Hive box files exist on disk but encryption key is missing/invalid '
            '(attempt $attempt/$maxReadAttempts)',
      );
      if (attempt < maxReadAttempts && retryDelay > Duration.zero) {
        await Future<void>.delayed(retryDelay * attempt);
      }
    }

    if (lastReadError != null) {
      // Transient Keystore / secure storage read failure: never delete keys or boxes.
      throw lastReadError;
    }

    existingBoxes ??= await hasExistingHiveBoxFiles(path: path);
    if (existingBoxes) {
      // Existing Hive files on disk without a valid key: never silently
      // generate a new key or delete user data without explicit consent.
      throw const CacheEncryptionKeyMissingException();
    }

    if (hasInvalidKeyFormat) {
      try {
        await secureStorage.delete(key: _encryptionKeyName);
      } catch (_) {}
    }

    final key = Hive.generateSecureKey();
    await secureStorage.write(
      key: _encryptionKeyName,
      value: base64UrlEncode(key),
    );
    return key;
  }

  // ==================== SETTINGS & ONBOARDING ====================

  /// Check if it's the first time the app is run
  bool isFirstTime() {
    return _settingsBox.get('isFirstTime', defaultValue: true) as bool;
  }

  /// Set first time flag
  Future<void> setFirstTime(bool value) async {
    await _settingsBox.put('isFirstTime', value);
  }

  // ==================== WEATHER CACHE ====================

  Box get _weatherBox => Hive.box(_weatherBoxName);

  /// Save current weather and optional forecast to cache.
  /// Only updates forecastList when a non-empty live forecast is provided.
  Future<void> saveWeatherData({
    required Map<String, dynamic> currentWeather,
    List<dynamic>? forecastList,
  }) async {
    await _weatherBox.put('currentWeather', currentWeather);
    if (forecastList != null && forecastList.isNotEmpty) {
      await _weatherBox.put('forecastList', forecastList);
    }
    await _weatherBox.put('lastUpdated', DateTime.now().toIso8601String());
  }

  /// Get cached current weather
  Map<String, dynamic>? getCachedCurrentWeather() {
    final data = _weatherBox.get('currentWeather');
    if (data != null) {
      return Map<String, dynamic>.from(data);
    }
    return null;
  }

  /// Get cached forecast list
  List<dynamic>? getCachedForecast() {
    final data = _weatherBox.get('forecastList');
    if (data != null) {
      return List<dynamic>.from(data);
    }
    return null;
  }

  /// Get weather cache timestamp
  DateTime? getWeatherCacheTime() {
    final timestamp = _weatherBox.get('lastUpdated');
    if (timestamp != null) {
      return DateTime.parse(timestamp);
    }
    return null;
  }

  /// Check if weather cache is stale (older than specified minutes)
  bool isWeatherCacheStale({int maxAgeMinutes = 30}) {
    final cacheTime = getWeatherCacheTime();
    if (cacheTime == null) return true;
    return DateTime.now().difference(cacheTime).inMinutes > maxAgeMinutes;
  }

  // ==================== TIPS CACHE ====================

  Box get _tipsBox => Hive.box(_tipsBoxName);

  /// Save tips list to cache
  Future<void> saveTipsData(List<Map<String, dynamic>> tips) async {
    await _tipsBox.put('tips', tips);
    await _tipsBox.put('lastUpdated', DateTime.now().toIso8601String());
  }

  /// Get cached tips list
  List<Map<String, dynamic>>? getCachedTips() {
    return _safeListOfMap(_tipsBox.get('tips'));
  }

  /// Get tips cache timestamp
  DateTime? getTipsCacheTime() {
    final timestamp = _tipsBox.get('lastUpdated');
    if (timestamp != null) {
      return DateTime.parse(timestamp);
    }
    return null;
  }

  // ==================== LOCATION CACHE ====================

  Box get _locationBox => Hive.box(_locationBoxName);

  /// Save detailed location to cache
  Future<void> saveLocationData(
      String detailedLocation, String shortLocation, double lat, double lon) async {
    await _locationBox.put('detailedLocation', detailedLocation);
    await _locationBox.put('shortLocation', shortLocation);
    await _locationBox.put('latitude', lat);
    await _locationBox.put('longitude', lon);
    await _locationBox.put('lastUpdated', DateTime.now().toIso8601String());
  }

  bool _isLocationCacheExpired() {
    final ts = _locationBox.get('lastUpdated') as String?;
    if (ts == null) return false;
    final parsed = DateTime.tryParse(ts);
    if (parsed == null) return true;
    return DateTime.now().difference(parsed) > locationCacheTtl;
  }

  void _purgeExpiredLocationIfNeeded() {
    if (_isLocationCacheExpired()) {
      _locationBox.delete('detailedLocation');
      _locationBox.delete('shortLocation');
      _locationBox.delete('latitude');
      _locationBox.delete('longitude');
      _locationBox.delete('lastUpdated');
    }
  }

  /// Get cached detailed location
  String? getCachedDetailedLocation() {
    _purgeExpiredLocationIfNeeded();
    return _locationBox.get('detailedLocation');
  }
  
  /// Get cached short location
  String? getCachedShortLocation() {
    _purgeExpiredLocationIfNeeded();
    return _locationBox.get('shortLocation');
  }

  /// Get cached coordinates
  Map<String, double>? getCachedCoordinates() {
    _purgeExpiredLocationIfNeeded();
    final lat = _locationBox.get('latitude');
    final lon = _locationBox.get('longitude');
    if (lat != null && lon != null) {
      return {'latitude': lat, 'longitude': lon};
    }
    return null;
  }

  // ==================== PESTS CACHE ====================

  Box get _pestsBox => Hive.box(_pestsBoxName);

  /// Save pests list to cache
  Future<void> savePestsData(List<Map<String, dynamic>> pests) async {
    await _pestsBox.put('pests', pests);
    await _pestsBox.put('pestsLastUpdated', DateTime.now().toIso8601String());
  }

  /// Get cached pests list
  List<Map<String, dynamic>>? getCachedPests() {
    return _safeListOfMap(_pestsBox.get('pests')) ?? _safeListOfMap(_tipsBox.get('pests'));
  }

  // ==================== DRUGS CACHE ====================

  static const String _drugsVersionKey = 'drugsCatalogVersion';

  Box get _drugsBox => Hive.box(_drugsBoxName);

  /// Save drugs list to cache
  Future<void> saveDrugsData(
    List<Map<String, dynamic>> drugs, {
    int? catalogVersion,
  }) async {
    await _drugsBox.put('drugs', drugs);
    await _drugsBox.put('drugsLastUpdated', DateTime.now().toIso8601String());
    if (catalogVersion != null) {
      await _drugsBox.put(_drugsVersionKey, catalogVersion);
    }
  }

  /// Get cached drugs catalog version (null for legacy unversioned caches)
  int? getCachedDrugsVersion() {
    final version = _drugsBox.get(_drugsVersionKey);
    return version is int ? version : null;
  }

  /// Get cached drugs list.
  /// Returns null if [expectedVersion] is provided and does not match the cached version.
  List<Map<String, dynamic>>? getCachedDrugs({int? expectedVersion}) {
    if (expectedVersion != null &&
        getCachedDrugsVersion() != expectedVersion) {
      return null;
    }
    return _safeListOfMap(_drugsBox.get('drugs')) ??
        _safeListOfMap(_tipsBox.get('drugs'));
  }

  /// Safe-convert nilai Hive ke List<Map<String, dynamic>>.
  /// Return null jika tipe tidak sesuai (data korup/legacy) sehingga
  /// pemanggil bisa fallback ke API tanpa crash.
  static List<Map<String, dynamic>>? _safeListOfMap(dynamic data) {
    if (data is! List) return null;
    final result = <Map<String, dynamic>>[];
    for (final item in data) {
      if (item is! Map) return null;
      try {
        result.add(Map<String, dynamic>.from(item));
      } catch (_) {
        return null;
      }
    }
    return result;
  }

  // ==================== UTILITY ====================

  /// Clear all cached data on logout (OWASP MASVS-AUTH-1 / MASWE-0037).
  /// Subscription status is re-synced from Supabase upon next login.
  ///
  /// Jika [preserveOtherUsersPendingSchedulesForUserId] diberikan, entri
  /// `plantingSchedule` yang berstatus pending milik akun lain tetap disimpan
  /// secara lokal dan tidak dihapus.
  Future<void> clearAllCache({
    String? preserveOtherUsersPendingSchedulesForUserId,
  }) async {
    _subscriptionExpiryTimer?.cancel();
    _subscriptionExpiryTimer = null;
    await _weatherBox.clear();
    await _tipsBox.clear();
    await _pestsBox.clear();
    await _drugsBox.clear();
    await _locationBox.clear();

    final scheduleBox = Hive.box(_plantingScheduleBoxName);
    final explicitUserId = preserveOtherUsersPendingSchedulesForUserId?.trim();
    final lastUserId = _settingsBox.get('lastScheduleUserId')?.toString().trim();
    final effectiveUserId = (explicitUserId != null && explicitUserId.isNotEmpty)
        ? explicitUserId
        : (lastUserId != null && lastUserId.isNotEmpty ? lastUserId : null);

    final keysToDelete = <dynamic>[];
    for (final entry in scheduleBox.toMap().entries) {
      final raw = entry.value;
      if (raw is! Map) {
        keysToDelete.add(entry.key);
        continue;
      }
      final owner = raw['owner_user_id']?.toString().trim();
      final state = raw['sync_state']?.toString();
      final hasOwner = owner != null && owner.isNotEmpty;
      final isPending = state == 'pending_upsert' || state == 'pending_delete';
      final isPendingOtherUser = hasOwner &&
          isPending &&
          (effectiveUserId == null || owner != effectiveUserId);
      if (!isPendingOtherUser) {
        keysToDelete.add(entry.key);
      }
    }
    for (final key in keysToDelete) {
      await scheduleBox.delete(key);
    }

    await _notificationHistoryBox.clear();
    await _chatSessionsBox.clear();
    await _settingsBox.clear();
    AppLogger().clearLogs();
  }

  /// Sinkronkan subscription dari server saat login.
  /// Dipanggil setelah user berhasil login agar status PRO yang tersimpan
  /// di database disinkronkan kembali ke Hive lokal.
  Future<void> restoreSubscriptionOnLogin() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;

      // Panggil fungsi sinkronisasi langsung dari database table (bukan metadata)
      await syncSubscriptionFromServer();
    } catch (e) {
      AppLogger().warning('CacheService', 'restoreSubscriptionOnLogin error', e);
    }
  }

  Box get _settingsBox => Hive.box(_settingsBoxName);

  /// Generic helper to get cached data from settings box
  T? getCachedData<T>(String key) {
    return _settingsBox.get(key) as T?;
  }

  /// Generic helper to save cached data to settings box
  Future<void> saveCachedData(String key, dynamic value) async {
    await _settingsBox.put(key, value);
  }

  /// Set offline mode preference (toggle manual oleh user)
  Future<void> setOfflineMode(bool value) async {
    await _settingsBox.put('offlineMode', value);
  }

  /// Get offline mode preference user (default: false = online)
  bool getUserPrefOfflineMode() {
    final v = _settingsBox.get('offlineMode');
    return v is bool ? v : false;
  }

  /// Catat status koneksi sistem (ditulis oleh ConnectivityService)
  Future<void> setConnected(bool value) async {
    await _settingsBox.put('connected', value);
  }

  /// Status koneksi sistem (default: true hingga ConnectivityService menulis status)
  bool isConnected() {
    final v = _settingsBox.get('connected');
    return v is bool ? v : true;
  }

  /// Offline efektif: preferensi user ATAU tidak ada koneksi internet
  bool getOfflineMode() {
    return getUserPrefOfflineMode() || !isConnected();
  }

  /// Save user profile
  Future<void> saveUserProfile({String? name, String? imagePath}) async {
    if (name != null) await _settingsBox.put('userName', name);
    if (imagePath != null) await _settingsBox.put('userImage', imagePath);

    // Broadcast update
    _profileUpdateController.add(getUserProfile());
  }

  /// Get user profile
  Map<String, String?> getUserProfile() {
    try {
      final name = _settingsBox.get('userName', defaultValue: 'Pak Tani');
      final image = _settingsBox.get('userImage');

      return {
        'name': name?.toString() ?? 'Pak Tani',
        'imagePath': image?.toString()
      };
    } catch (e) {
      AppLogger().warning('CacheService', 'Error getting user profile', e);
      return {'name': 'Pak Tani', 'imagePath': null};
    }
  }

  // ==================== SUBSCRIPTION & PREMIUM ====================

  Timer? _subscriptionExpiryTimer;

  String _getUserSubKey(String key) {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null && user.id.isNotEmpty) {
        return 'sub_${user.id}_$key';
      }
    } catch (_) {}
    return 'sub_guest_$key';
  }

  void _scheduleExpiryTimer(DateTime expiryDate) {
    _subscriptionExpiryTimer?.cancel();
    final remaining = expiryDate.difference(DateTime.now());
    if (remaining.isNegative) {
      _handleSubscriptionExpired();
      return;
    }

    _subscriptionExpiryTimer = Timer(remaining, () {
      _handleSubscriptionExpired();
    });
  }

  void _handleSubscriptionExpired() {
    final activeKey = _getUserSubKey('isPremiumActive');
    _settingsBox.put(activeKey, false);
    _subscriptionExpiryTimer?.cancel();
    _subscriptionExpiryTimer = null;
    _subscriptionUpdateController.add(getSubscriptionDetails());
  }

  /// Cek apakah status premium sedang aktif
  bool isPremiumActive() {
    try {
      final activeKey = _getUserSubKey('isPremiumActive');
      final expiryKey = _getUserSubKey('premiumExpiryDate');

      final isActive = _settingsBox.get(activeKey, defaultValue: false) as bool;
      if (!isActive) return false;

      final expiryStr = _settingsBox.get(expiryKey) as String?;
      if (expiryStr != null) {
        final expiryDate = DateTime.parse(expiryStr);
        if (DateTime.now().isAfter(expiryDate)) {
          _settingsBox.put(activeKey, false);
          _subscriptionExpiryTimer?.cancel();
          _subscriptionExpiryTimer = null;
          return false;
        } else {
          // Jadwalkan timer otomatis jika belum aktif
          if (_subscriptionExpiryTimer == null ||
              !_subscriptionExpiryTimer!.isActive) {
            _scheduleExpiryTimer(expiryDate);
          }
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Batas jawaban chatbot untuk akun gratis dalam satu hari.
  static const int freeChatLimit = 5;

  /// Batas kirim gambar untuk akun gratis dalam satu hari.
  static const int freeImageLimit = 3;

  /// Penanda periode kuota chat gratis, dalam format 'YYYY-MM-DD'.
  ///
  /// Kuota gratis berlaku per hari kalender, mengikuti waktu lokal perangkat.
  /// Alih-alih memakai timer yang bisa terlewat saat app tidak berjalan,
  /// periode disimpan bersama counter lalu dibandingkan setiap kali dibaca.
  String _currentQuotaPeriod() {
    final now = DateTime.now();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }

  /// Jumlah jawaban chatbot yang sudah terpakai pada periode berjalan.
  ///
  /// Sengaja tidak menulis apa pun supaya tetap sinkron dipanggil dari UI.
  /// Penulisan periode baru dilakukan [incrementFreeChatCount] saat chat
  /// pertama di hari berikutnya.
  int _effectiveFreeChatCount() {
    final countKey = _getUserSubKey('freeChatCount');
    final periodKey = _getUserSubKey('freeChatPeriod');
    final storedPeriod = _settingsBox.get(periodKey) as String?;

    if (storedPeriod != _currentQuotaPeriod()) return 0;
    return _settingsBox.get(countKey, defaultValue: 0) as int;
  }

  int _effectiveFreeImageCount() {
    final countKey = _getUserSubKey('freeImageCount');
    final periodKey = _getUserSubKey('freeImagePeriod');
    final storedPeriod = _settingsBox.get(periodKey) as String?;

    if (storedPeriod != _currentQuotaPeriod()) return 0;
    return _settingsBox.get(countKey, defaultValue: 0) as int;
  }

  /// Tengah malam berikutnya, saat kuota gratis terisi ulang.
  ///
  /// DateTime menormalkan tanggal yang melewati akhir bulan, jadi menambah
  /// satu hari tetap benar pada 31 Desember maupun 28 Februari.
  DateTime _nextQuotaReset() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + 1);
  }

  /// Ambil detail status langganan spesifik untuk akun yang sedang login
  Map<String, dynamic> getSubscriptionDetails() {
    final active = isPremiumActive();
    final planKey = _getUserSubKey('premiumPlanName');
    final expiryKey = _getUserSubKey('premiumExpiryDate');

    final planName =
        _settingsBox.get(planKey, defaultValue: 'Gratis') as String;
    final expiryStr = _settingsBox.get(expiryKey) as String?;
    final chatCount = _effectiveFreeChatCount();
    final imageCount = _effectiveFreeImageCount();

    return {
      'isActive': active,
      'planName': active ? planName : 'Gratis',
      'expiryDate': expiryStr != null ? DateTime.tryParse(expiryStr) : null,
      'freeChatLimit': freeChatLimit,
      'freeChatUsed': chatCount,
      'remainingFreeChats': (freeChatLimit - chatCount).clamp(0, freeChatLimit),
      'freeImageLimit': freeImageLimit,
      'freeImageUsed': imageCount,
      'remainingFreeImages': (freeImageLimit - imageCount).clamp(0, freeImageLimit),
      'freeChatResetDate': _nextQuotaReset(),
    };
  }

  Future<void> setSubscription({
    required bool isActive,
    String? planName,
    DateTime? expiryDate,
  }) async {
    final activeKey = _getUserSubKey('isPremiumActive');
    final planKey = _getUserSubKey('premiumPlanName');
    final expiryKey = _getUserSubKey('premiumExpiryDate');

    await _settingsBox.put(activeKey, isActive);
    await _settingsBox.put('global_isPremiumActive', isActive);

    if (planName != null) {
      await _settingsBox.put(planKey, planName);
      await _settingsBox.put('global_premiumPlanName', planName);
    }
    if (expiryDate != null) {
      await _settingsBox.put(expiryKey, expiryDate.toIso8601String());
      await _settingsBox.put(
          'global_premiumExpiryDate', expiryDate.toIso8601String());
      _scheduleExpiryTimer(expiryDate);
    } else if (!isActive) {
      await _settingsBox.put(activeKey, false);
      await _settingsBox.put('global_isPremiumActive', false);
      await _settingsBox.delete(planKey);
      await _settingsBox.delete('global_premiumPlanName');
      await _settingsBox.delete(expiryKey);
      await _settingsBox.delete('global_premiumExpiryDate');
      _subscriptionExpiryTimer?.cancel();
      _subscriptionExpiryTimer = null;
    }

    _subscriptionUpdateController.add(getSubscriptionDetails());
  }

  Future<void> syncSubscriptionFromServer() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;

      Map<dynamic, dynamic>? subData;

      try {
        final response = await Supabase.instance.client
            .rpc('get_or_sync_user_subscription')
            .timeout(const Duration(seconds: 15));
        if (response != null && response is Map) {
          subData = response;
        }
      } catch (rpcError) {
        AppLogger().warning('CacheService', 'RPC error, fallback to table query', rpcError);
        // Fallback: Query tabel public.subscriptions langsung
        final rows = await Supabase.instance.client
            .from('subscriptions')
            .select()
            .eq('user_id', user.id)
            .eq('status', 'active')
            .gt('expires_at', DateTime.now().toIso8601String())
            .order('expires_at', ascending: false)
            .limit(1)
            .timeout(const Duration(seconds: 15));

        if (rows.isNotEmpty) {
          final row = rows.first;
          subData = {
            'is_active': true,
            'plan_name': row['plan_name'],
            'expires_at': row['expires_at'],
          };
        } else {
          subData = {
            'is_active': false,
            'plan_name': 'Gratis',
            'expires_at': null,
          };
        }
      }

      if (subData != null) {
        final isActive = subData['is_active'] as bool? ?? false;
        final planName = subData['plan_name'] as String?;
        final expiresAtStr = subData['expires_at'] as String?;
        final expiresAt = expiresAtStr != null ? DateTime.tryParse(expiresAtStr) : null;

        if (isActive && expiresAt != null && expiresAt.isAfter(DateTime.now())) {
          await setSubscription(
            isActive: true,
            planName: planName,
            expiryDate: expiresAt,
          );
        } else {
          // Server tidak menemukan subscription aktif — paksa reset lokal ke Gratis
          await setSubscription(isActive: false);
        }
      } else {
        await setSubscription(isActive: false);
      }

      await _settingsBox.put(_getUserSubKey('lastSubSync'), DateTime.now().toIso8601String());
    } catch (e) {
      AppLogger().warning('CacheService', 'syncSubscriptionFromServer error', e);
    }
  }

  Future<int> incrementFreeChatCount() async {
    final countKey = _getUserSubKey('freeChatCount');
    final periodKey = _getUserSubKey('freeChatPeriod');

    final next = _effectiveFreeChatCount() + 1;
    await _settingsBox.put(countKey, next);
    await _settingsBox.put(periodKey, _currentQuotaPeriod());

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        final res = await Supabase.instance.client
            .rpc('increment_daily_chat_quota', params: {'p_daily_limit': 5})
            .timeout(const Duration(seconds: 15));
        if (res is Map && res['allowed'] == false) {
          await _settingsBox.put(countKey, freeChatLimit);
        }
      }
    } catch (e) {
      AppLogger().warning('CacheService', 'sync increment_daily_chat_quota error', e);
    }

    _subscriptionUpdateController.add(getSubscriptionDetails());
    return next;
  }

  Future<void> refundFreeChatCount() async {
    final countKey = _getUserSubKey('freeChatCount');
    final current = _effectiveFreeChatCount();
    if (current <= 0) return;

    await _settingsBox.put(countKey, current - 1);

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        await Supabase.instance.client
            .rpc('refund_daily_chat_quota')
            .timeout(const Duration(seconds: 15));
      }
    } catch (e) {
      AppLogger().warning('CacheService', 'sync refund_daily_chat_quota error', e);
    }

    _subscriptionUpdateController.add(getSubscriptionDetails());
  }

  /// Reset counter chat gratis sebelum periodenya habis
  Future<void> resetFreeChatCount() async {
    final countKey = _getUserSubKey('freeChatCount');
    final periodKey = _getUserSubKey('freeChatPeriod');

    await _settingsBox.put(countKey, 0);
    await _settingsBox.put(periodKey, _currentQuotaPeriod());

    _subscriptionUpdateController.add(getSubscriptionDetails());
  }

  Future<int> incrementFreeImageCount() async {
    final countKey = _getUserSubKey('freeImageCount');
    final periodKey = _getUserSubKey('freeImagePeriod');

    final next = _effectiveFreeImageCount() + 1;
    await _settingsBox.put(countKey, next);
    await _settingsBox.put(periodKey, _currentQuotaPeriod());

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        final res = await Supabase.instance.client
            .rpc('increment_daily_image_quota', params: {'p_daily_limit': 3})
            .timeout(const Duration(seconds: 15));
        if (res is Map && res['allowed'] == false) {
          await _settingsBox.put(countKey, freeImageLimit);
        }
      }
    } catch (e) {
      AppLogger().warning('CacheService', 'sync increment_daily_image_quota error', e);
    }

    _subscriptionUpdateController.add(getSubscriptionDetails());
    return next;
  }

  Future<void> refundFreeImageCount() async {
    final countKey = _getUserSubKey('freeImageCount');
    final current = _effectiveFreeImageCount();
    if (current <= 0) return;

    await _settingsBox.put(countKey, current - 1);

    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        await Supabase.instance.client
            .rpc('refund_daily_image_quota')
            .timeout(const Duration(seconds: 15));
      }
    } catch (e) {
      AppLogger().warning('CacheService', 'sync refund_daily_image_quota error', e);
    }

    _subscriptionUpdateController.add(getSubscriptionDetails());
  }

  Future<void> resetFreeImageCount() async {
    final countKey = _getUserSubKey('freeImageCount');
    final periodKey = _getUserSubKey('freeImagePeriod');

    await _settingsBox.put(countKey, 0);
    await _settingsBox.put(periodKey, _currentQuotaPeriod());

    _subscriptionUpdateController.add(getSubscriptionDetails());
  }

  // ==================== NOTIFICATION SETTINGS ====================

  /// Save notification settings
  Future<void> saveNotificationSettings(NotificationSettings settings) async {
    await _settingsBox.put('notificationSettings', settings.toJson());
  }

  /// Get notification settings (returns default if not set)
  NotificationSettings getNotificationSettings() {
    final data = _settingsBox.get('notificationSettings');
    if (data != null) {
      return NotificationSettings.fromJson(Map<String, dynamic>.from(data));
    }
    return const NotificationSettings();
  }

  /// Get last rain date for smart watering feature
  DateTime? getLastRainDate() {
    final timestamp = _settingsBox.get('lastRainDate');
    if (timestamp != null) {
      return DateTime.parse(timestamp);
    }
    return null;
  }

  /// Set last rain date
  Future<void> setLastRainDate(DateTime date) async {
    await _settingsBox.put('lastRainDate', date.toIso8601String());
  }

  // ==================== NOTIFICATION HISTORY ====================

  Box get _notificationHistoryBox => Hive.box(_notificationHistoryBoxName);

  /// Save a new notification to history
  Future<void> saveNotification(Map<String, dynamic> notification) async {
    // Gunakan timestamp sebagai key untuk sorting mudah
    await _notificationHistoryBox.add(notification);
  }

  /// Get all history, sorted by newest first
  /// Riwayat notifikasi yang sudah tayang, terbaru lebih dulu.
  ///
  /// Box ini menyimpan dua macam entri. Notifikasi yang sudah berbunyi, dan
  /// pengingat yang baru dijadwalkan. Yang kedua menyimpan waktu jatuh
  /// temponya di masa depan, sehingga ikut mengacak urutan dan menampilkan
  /// "13 jam lagi" di tengah daftar riwayat.
  ///
  /// Layar ini adalah riwayat, jadi entri yang waktunya belum tiba disaring.
  /// Ia tidak dihapus, hanya belum ditampilkan, dan akan muncul dengan
  /// sendirinya begitu waktunya lewat.
  ///
  /// Sisanya diurutkan menurun berdasarkan 'timestamp', yaitu waktu yang juga
  /// tampil di layar, supaya urutan yang terlihat cocok dengan angka yang
  /// terbaca. 'createdAt' dipakai hanya sebagai pemecah seri.
  List<Map<String, dynamic>> getNotificationHistory() {
    final now = DateTime.now();

    final entries = _notificationHistoryBox.values
        .toList()
        .asMap()
        .entries
        .map((e) => (seq: e.key, data: Map<String, dynamic>.from(e.value)))
        .where((e) {
      final t = DateTime.tryParse(e.data['timestamp'] ?? '');
      return t != null && !t.isAfter(now);
    }).toList();

    entries.sort((a, b) {
      final tA = DateTime.parse(a.data['timestamp']);
      final tB = DateTime.parse(b.data['timestamp']);
      final byTime = tB.compareTo(tA);
      if (byTime != 0) return byTime;

      final cA = DateTime.tryParse(a.data['createdAt'] ?? '');
      final cB = DateTime.tryParse(b.data['createdAt'] ?? '');
      if (cA != null && cB != null) return cB.compareTo(cA);

      return b.seq.compareTo(a.seq);
    });

    return entries.map((e) => e.data).toList();
  }

  /// Remove semua history dengan ID tertentu
  Future<void> removeNotification(int id) async {
    final history = _notificationHistoryBox.values.toList();
    for (int i = history.length - 1; i >= 0; i--) {
      if (history[i]['id'] == id) {
        await _notificationHistoryBox.deleteAt(i);
      }
    }
  }

  /// Clear all history
  Future<void> clearNotificationHistory() async {
    await _notificationHistoryBox.clear();
  }

  // ==================== RAW DATA (generic key-value) ====================

  /// Save arbitrary raw string data by key (used for generic caching like history)
  Future<void> saveRawData(String key, String value) async {
    await _settingsBox.put(key, value);
  }

  /// Get arbitrary raw string data by key
  String? getRawData(String key) {
    final v = _settingsBox.get(key);
    return v?.toString();
  }

  // ==================== CHAT SESSIONS ====================

  Box get _chatSessionsBox => Hive.box(_chatSessionsBoxName);

  /// Save or update a chat session
  Future<void> saveChatSession(ChatSession session) async {
    await _chatSessionsBox.put(session.id, session.toJson());
  }

  /// Get all chat sessions, sorted by newest updated first
  List<ChatSession> getChatSessions() {
    final values = _chatSessionsBox.values.toList();
    final List<ChatSession> sessions = [];

    for (final item in values) {
      if (item is Map) {
        try {
          sessions.add(ChatSession.fromJson(Map<String, dynamic>.from(item)));
        } catch (e) {
          AppLogger().warning('CacheService', 'Error parsing chat session', e);
        }
      }
    }

    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return sessions;
  }

  /// Get a single chat session by ID
  ChatSession? getChatSession(String id) {
    final data = _chatSessionsBox.get(id);
    if (data != null && data is Map) {
      try {
        return ChatSession.fromJson(Map<String, dynamic>.from(data));
      } catch (e) {
        AppLogger().warning('CacheService', 'Error parsing chat session $id', e);
      }
    }
    return null;
  }

  /// Delete a chat session by ID
  Future<void> deleteChatSession(String id) async {
    await _chatSessionsBox.delete(id);
  }

  /// Clear all chat sessions
  Future<void> clearAllChatSessions() async {
    await _chatSessionsBox.clear();
  }

  /// Save last active chat session ID
  Future<void> setLastActiveChatSessionId(String? id) async {
    if (id == null) {
      await _settingsBox.delete('lastActiveChatSessionId');
    } else {
      await _settingsBox.put('lastActiveChatSessionId', id);
    }
  }

  /// Get last active chat session ID
  String? getLastActiveChatSessionId() {
    return _settingsBox.get('lastActiveChatSessionId') as String?;
  }
}

