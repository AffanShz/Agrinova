import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/data/repositories/drug_repository.dart';
import 'package:agrinova/features/chatbot/widgets/chat_bubble.dart';

class _ThrowingAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    throw StateError('AssetBundle should not be read when cache is valid');
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    throw StateError('AssetBundle should not be read when cache is valid');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late CacheService cacheService;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('drug_repository_test_');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => tempDir.path,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (MethodCall methodCall) async => null,
    );
    await CacheService.init(tempDir.path);
    cacheService = CacheService();
  });

  setUp(() async {
    await cacheService.clearAllCache();
    await cacheService.setOfflineMode(false);
    DrugCatalogLoader.clearCache();
  });

  tearDownAll(() async {
    try {
      await Hive.deleteFromDisk();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    } catch (_) {}
  });

  group('DrugRepository catalog & cache invalidation', () {
    test('loads all 40 catalog items with normalized organik and corrected AKA-003', () async {
      final repo = DrugRepository(cacheService: cacheService);
      final drugs = await repo.fetchDrugs();

      expect(drugs.length, 40);

      for (final drug in drugs) {
        expect((drug['peringatan'] as String).trim(), isNotEmpty,
            reason: 'peringatan must be non-empty for ${drug['id']}');
      }

      final organicDrugs = drugs.where((d) => d['organik'] == true).toList();
      expect(organicDrugs.length, 5);
      expect(
        organicDrugs.map((d) => d['id']).toSet(),
        equals({'ORG-001', 'ORG-002', 'ORG-003', 'ORG-004', 'ORG-005'}),
      );

      final aka003 = drugs.firstWhere((d) => d['id'] == 'AKA-003');
      final warning = aka003['peringatan'] as String;
      expect(warning.toLowerCase(), contains('adultisida'));
      expect(warning.toLowerCase(), isNot(contains('akarisida ovosida')));

      expect(cacheService.getCachedDrugsVersion(), DrugRepository.catalogVersion);
    });

    test('invalidates legacy unversioned Hive cache and reloads bundled catalog', () async {
      await cacheService.saveDrugsData([
        {
          'id': 'AKA-003',
          'nama': 'Apollo 500 SC',
          'kategori': 'Akarisida',
          'peringatan': 'kombinasikan dengan akarisida ovosida',
        },
      ]);
      expect(cacheService.getCachedDrugsVersion(), isNull);
      expect(
        cacheService.getCachedDrugs(expectedVersion: DrugRepository.catalogVersion),
        isNull,
      );

      final repo = DrugRepository(cacheService: cacheService);
      final drugs = await repo.fetchDrugs();

      expect(drugs.length, 40);
      final aka003 = drugs.firstWhere((d) => d['id'] == 'AKA-003');
      expect((aka003['peringatan'] as String).toLowerCase(), contains('adultisida'));
      expect(cacheService.getCachedDrugsVersion(), DrugRepository.catalogVersion);
    });

    test('invalidates outdated versioned cache even when offline mode is active', () async {
      await cacheService.saveDrugsData(
        [
          {
            'id': 'STALE-1',
            'nama': 'Stale Product',
            'kategori': 'Insektisida',
            'peringatan': 'old warning',
          },
        ],
        catalogVersion: DrugRepository.catalogVersion - 1,
      );
      await cacheService.setOfflineMode(true);

      final repo = DrugRepository(cacheService: cacheService);
      final drugs = await repo.fetchDrugs();

      expect(drugs.length, 40);
      expect(drugs.any((d) => d['id'] == 'STALE-1'), isFalse);
      expect(cacheService.getCachedDrugsVersion(), DrugRepository.catalogVersion);
    });

    test('serves matching versioned Hive cache without re-reading asset bundle', () async {
      await cacheService.saveDrugsData(
        [
          {
            'id': 'CACHED-1',
            'nama': 'Cached Product',
            'kategori': 'Organik',
            'organik': true,
            'peringatan': 'Simpan di tempat sejuk.',
          },
        ],
        catalogVersion: DrugRepository.catalogVersion,
      );

      final repo = DrugRepository(
        cacheService: cacheService,
        assetBundle: _ThrowingAssetBundle(),
      );
      final drugs = await repo.fetchDrugs();

      expect(drugs.length, 1);
      expect(drugs.first['id'], 'CACHED-1');
      expect(drugs.first['organik'], isTrue);
    });

    test('DrugCatalogLoader routes through DrugRepository and preserves organik flag', () async {
      final repo = DrugRepository(cacheService: cacheService);
      final catalog = await DrugCatalogLoader.loadCatalog(drugRepository: repo);

      expect(catalog.length, 40);
      final org001 = catalog.firstWhere((d) => d['id'] == 'ORG-001');
      expect(org001['organik'], isTrue);
      expect(org001['peringatan'], isNotEmpty);
    });
  });
}
