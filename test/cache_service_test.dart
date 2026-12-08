import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:agrinova/core/services/cache_service.dart';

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
}
