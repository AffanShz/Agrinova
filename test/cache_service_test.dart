import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/core/services/secure_storage_config.dart';
import 'package:agrinova/data/models/chat_session.dart';

class _FakeSecureStorage extends FlutterSecureStorage {
  final Map<String, String> store = {};
  int readCalls = 0;
  int deleteCalls = 0;
  int writeCalls = 0;
  int failReadsRemaining = 0;
  bool failAllReads = false;

  _FakeSecureStorage({Map<String, String>? initial}) {
    if (initial != null) {
      store.addAll(initial);
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    readCalls++;
    if (failAllReads || failReadsRemaining > 0) {
      if (failReadsRemaining > 0) {
        failReadsRemaining--;
      }
      throw PlatformException(
        code: 'KEYSTORE_BUSY',
        message: 'Transient Android Keystore read failure',
      );
    }
    return store[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writeCalls++;
    if (value == null) {
      store.remove(key);
    } else {
      store[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    deleteCalls++;
    store.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  group('CacheService Tests', () {
    setUpAll(() async {
      tempDir = Directory.systemTemp.createTempSync('cache_service_test_');

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall methodCall) async {
          return tempDir.path;
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (MethodCall methodCall) async {
          return null;
        },
      );
      await CacheService.init(tempDir.path);
    });

    tearDownAll(() async {
      try {
        await Hive.deleteFromDisk();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('Initialization works and boxes are opened', () async {
      final cacheService = CacheService();

      expect(cacheService.isFirstTime(), true);

      await cacheService.setFirstTime(false);
      expect(cacheService.isFirstTime(), false);
    });

    test('Offline mode toggle works', () async {
      final cacheService = CacheService();

      expect(cacheService.getUserPrefOfflineMode(), false);

      await cacheService.setOfflineMode(true);
      expect(cacheService.getUserPrefOfflineMode(), true);

      await cacheService.setOfflineMode(false);
      expect(cacheService.getUserPrefOfflineMode(), false);
    });
  });

  group('CacheService Data Safety & Hardening Tests', () {
    late Directory isolatedDir;

    setUp(() {
      isolatedDir = Directory.systemTemp.createTempSync('cache_safety_test_');
    });

    tearDown(() async {
      try {
        await Hive.close();
        if (isolatedDir.existsSync()) {
          isolatedDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('createHardenedSecureStorage disables resetOnError and enables migration', () {
      final storage = createHardenedSecureStorage();
      expect(storage.aOptions.params['resetOnError'], 'false');
      expect(storage.aOptions.params['migrateOnAlgorithmChange'], 'true');
      expect(
        storage.aOptions.params['keyCipherAlgorithm'],
        'RSA_ECB_OAEPwithSHA_256andMGF1Padding',
      );
      expect(
        storage.aOptions.params['storageCipherAlgorithm'],
        'AES_GCM_NoPadding',
      );
      expect(
        storage.iOptions.params['accessibility'],
        'first_unlock_this_device',
      );
      expect(storage.iOptions.params['synchronizable'], 'false');
    });

    test('Old data remains readable with old encryption key', () async {
      final legacyKey = Hive.generateSecureKey();
      final legacyKeyEncoded = base64UrlEncode(legacyKey);
      final fakeStorage = _FakeSecureStorage(
        initial: {'hive_encryption_key': legacyKeyEncoded},
      );

      // Simulate legacy app writing schedules, chats, and settings with old key
      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
      );
      final cache = CacheService();
      await cache.setFirstTime(false);
      await cache.saveUserProfile(name: 'Pak Budi');
      await Hive.box('plantingSchedule').put(1, {
        'id': 1,
        'plant_name': 'Padi IR64',
      });
      await cache.saveChatSession(
        ChatSession(
          id: 'session-1',
          title: 'Tanya Pupuk',
          messages: const [],
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 2),
        ),
      );

      // Close and re-init with the same legacy encryption key
      await Hive.close();
      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
      );

      expect(fakeStorage.store['hive_encryption_key'], legacyKeyEncoded);
      expect(fakeStorage.deleteCalls, 0);
      expect(cache.isFirstTime(), false);
      expect(cache.getUserProfile()['name'], 'Pak Budi');
      expect(
        (Hive.box('plantingSchedule').get(1) as Map)['plant_name'],
        'Padi IR64',
      );
      expect(cache.getChatSession('session-1')?.title, 'Tanya Pupuk');
    });

    test('Transient key read failure retries and does not delete data', () async {
      final existingKey = Hive.generateSecureKey();
      final existingKeyEncoded = base64UrlEncode(existingKey);
      final fakeStorage = _FakeSecureStorage(
        initial: {'hive_encryption_key': existingKeyEncoded},
      );

      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
      );
      final cache = CacheService();
      await cache.saveUserProfile(name: 'Bu Sari');
      await Hive.box('plantingSchedule').put(42, {'plant_name': 'Cabai Rawit'});
      await Hive.close();

      // Case 1: Transient failure twice, succeeds on 3rd attempt
      fakeStorage.failReadsRemaining = 2;
      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
        maxKeyReadAttempts: 3,
        retryDelay: Duration.zero,
      );
      expect(fakeStorage.deleteCalls, 0);
      expect(fakeStorage.store['hive_encryption_key'], existingKeyEncoded);
      expect(cache.getUserProfile()['name'], 'Bu Sari');
      expect(
        (Hive.box('plantingSchedule').get(42) as Map)['plant_name'],
        'Cabai Rawit',
      );

      await Hive.close();

      // Case 2: All retries fail -> throws without deleting key or Hive boxes
      fakeStorage.failAllReads = true;
      await expectLater(
        CacheService.initForTesting(
          path: isolatedDir.path,
          secureStorage: fakeStorage,
          maxKeyReadAttempts: 3,
          retryDelay: Duration.zero,
        ),
        throwsA(isA<PlatformException>()),
      );
      expect(fakeStorage.deleteCalls, 0);
      expect(fakeStorage.store['hive_encryption_key'], existingKeyEncoded);

      // Once Keystore recovers, all local data is still intact
      fakeStorage.failAllReads = false;
      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
      );
      expect(cache.getUserProfile()['name'], 'Bu Sari');
      expect(
        (Hive.box('plantingSchedule').get(42) as Map)['plant_name'],
        'Cabai Rawit',
      );
    });

    test('One corrupted box is reset in isolation without deleting other boxes',
        () async {
      final key = Hive.generateSecureKey();
      final fakeStorage = _FakeSecureStorage(
        initial: {'hive_encryption_key': base64UrlEncode(key)},
      );

      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
      );
      final cache = CacheService();
      await cache.saveWeatherData(
        currentWeather: {'temp': 29, 'city': 'Bandung'},
      );
      await cache.saveUserProfile(name: 'Pak Joko');
      await Hive.box('plantingSchedule').put(7, {'plant_name': 'Tomat'});
      await cache.saveChatSession(
        ChatSession(
          id: 'chat-keep',
          title: 'Hama Daun',
          messages: const [],
          createdAt: DateTime(2026, 2, 1),
          updatedAt: DateTime(2026, 2, 1),
        ),
      );
      await Hive.close();

      // Corrupt ONLY weatherCache box on disk (re-encrypt with a different key)
      final wrongKey = Hive.generateSecureKey();
      Hive.init(isolatedDir.path);
      await Hive.deleteBoxFromDisk('weatherCache');
      final corruptedWeather = await Hive.openBox(
        'weatherCache',
        encryptionCipher: HiveAesCipher(wrongKey),
      );
      await corruptedWeather.put('currentWeather', {'temp': 99});
      await Hive.close();

      // Re-init with the original key: only weatherCache should be reset
      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
      );

      expect(cache.getCachedCurrentWeather(), isNull);
      expect(cache.getUserProfile()['name'], 'Pak Joko');
      expect(
        (Hive.box('plantingSchedule').get(7) as Map)['plant_name'],
        'Tomat',
      );
      expect(cache.getChatSession('chat-keep')?.title, 'Hama Daun');
    });

    test('clearAllCache clears all user data across all boxes and AppLogger',
        () async {
      final fakeStorage = _FakeSecureStorage();
      await CacheService.initForTesting(
        path: isolatedDir.path,
        secureStorage: fakeStorage,
      );
      final cache = CacheService();

      await cache.saveWeatherData(
        currentWeather: {'temp': 30},
        forecastList: [
          {'dt': 1},
        ],
      );
      await cache.saveTipsData([
        {'id': '1', 'title': 'Tip'},
      ]);
      await cache.savePestsData([
        {'id': '1', 'name': 'Wereng'},
      ]);
      await cache.saveDrugsData(
        [
          {'id': '1', 'name': 'Fungisida'},
        ],
        catalogVersion: 3,
      );
      await cache.saveLocationData('Bandung, Jawa Barat', 'Bandung', -6.9, 107.6);
      await Hive.box('plantingSchedule').put(1, {'plant_name': 'Jagung'});
      await cache.saveNotification({
        'id': 1,
        'title': 'Siram',
        'timestamp': DateTime(2026, 1, 1).toIso8601String(),
      });
      await cache.saveChatSession(
        ChatSession(
          id: 'c1',
          title: 'Chat 1',
          messages: const [],
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
        ),
      );
      await cache.saveUserProfile(name: 'Pak Tani Pro');
      await cache.setSubscription(
        isActive: true,
        planName: 'Pro Bulanan',
        expiryDate: DateTime.now().add(const Duration(days: 30)),
      );
      AppLogger().info('Test', 'Sensitive log entry before logout');
      expect(AppLogger().logs, isNotEmpty);

      await cache.clearAllCache();

      expect(Hive.box('weatherCache').isEmpty, isTrue);
      expect(Hive.box('tipsCache').isEmpty, isTrue);
      expect(Hive.box('pestsCache').isEmpty, isTrue);
      expect(Hive.box('drugsCache').isEmpty, isTrue);
      expect(Hive.box('locationCache').isEmpty, isTrue);
      expect(Hive.box('plantingSchedule').isEmpty, isTrue);
      expect(Hive.box('notificationHistory').isEmpty, isTrue);
      expect(Hive.box('chatSessionsCache').isEmpty, isTrue);
      expect(Hive.box('settingsCache').isEmpty, isTrue);
      expect(cache.isPremiumActive(), isFalse);
      expect(AppLogger().logs, isEmpty);
    });
  });
}
