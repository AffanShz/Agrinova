import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:agrinova/core/services/cache_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CacheService Tests', () {
    setUpAll(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall methodCall) async {
          return '.';
        },
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (MethodCall methodCall) async {
          return null;
        },
      );
      await Hive.initFlutter('test_hive_cache');
    });

    tearDownAll(() async {
      await Hive.deleteFromDisk();
    });

    test('Initialization works and boxes are opened', () async {
      await CacheService.init();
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
