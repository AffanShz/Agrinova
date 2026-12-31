import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/data/datasources/pest_scanner_service.dart';
import 'package:agrinova/data/models/prediction_history.dart';
import 'package:agrinova/data/repositories/drug_repository.dart';
import 'package:agrinova/features/chatbot/widgets/chat_bubble.dart';
import 'package:agrinova/features/scanner/bloc/scanner_bloc.dart';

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

  group('Asset validation: katalog_obat_tanaman.json', () {
    test(
        'has 40 entries with valid nomor_izin, status_izin, phi_hari and Permentan 43/2019 crop rules',
        () async {
      final jsonString =
          await rootBundle.loadString('katalog_obat_tanaman.json');
      final rawList = jsonDecode(jsonString) as List<dynamic>;
      expect(rawList.length, 40);

      final phiRegex = RegExp(
        r'interval pra-panen\s+(?:minimal\s+)?(\d+)\s+hari',
        caseSensitive: false,
      );

      final prohibitedIds = <String>[];

      for (final raw in rawList) {
        final item = Map<String, dynamic>.from(raw as Map);
        final id = item['id'] as String;

        expect(item.containsKey('nomor_izin'), isTrue, reason: '$id missing nomor_izin');
        expect(item.containsKey('status_izin'), isTrue, reason: '$id missing status_izin');
        expect(item.containsKey('phi_hari'), isTrue, reason: '$id missing phi_hari');

        expect(item['nomor_izin'], isNull, reason: '$id nomor_izin must be null');
        expect(item['status_izin'], isNot('terdaftar'),
            reason: '$id must never use terdaftar');

        if (id == 'BAK-001') {
          expect(item['status_izin'], 'dilarang');
          prohibitedIds.add(id);
        } else {
          expect(item['status_izin'], 'belum_diverifikasi',
              reason: '$id should be belum_diverifikasi');
        }

        final warning = item['peringatan'] as String;
        final match = phiRegex.firstMatch(warning);
        final expectedPhi = match != null ? int.parse(match.group(1)!) : null;
        expect(item['phi_hari'], expectedPhi,
            reason: '$id phi_hari must match warning text "$warning"');

        final activeIngredient =
            (item['bahan_aktif'] as String).toLowerCase();
        final crops = (item['tanaman'] as List)
            .map((e) => e.toString().toLowerCase())
            .toList();
        if (activeIngredient.contains('klorpirifos') ||
            activeIngredient.contains('metomil')) {
          expect(crops, isNot(contains('padi')),
              reason: '$id ($activeIngredient) must not list Padi');
        }
      }

      expect(prohibitedIds, equals(['BAK-001']));

      final ins007 = rawList.firstWhere((e) => e['id'] == 'INS-007') as Map;
      expect(ins007['tanaman'], isNot(contains('Padi')));
      expect(ins007['sasaran'], isNot(contains('Penggerek batang padi')));

      final ins010 = rawList.firstWhere((e) => e['id'] == 'INS-010') as Map;
      expect(ins010['tanaman'], isNot(contains('Padi')));
      expect(ins010['sasaran'], isNot(contains('Hama gudang serangga tanah padi')));
    });
  });

  group('DrugRepository catalog, safety filtering & cache invalidation', () {
    test(
        'returns 39 products excluding BAK-001 on asset and memory paths with normalized fields',
        () async {
      expect(DrugRepository.catalogVersion, 3);

      final repo = DrugRepository(cacheService: cacheService);
      final drugs = await repo.fetchDrugs();

      expect(drugs.length, 39);
      expect(drugs.any((d) => d['id'] == 'BAK-001'), isFalse);
      expect(drugs.any((d) => d['status_izin'] == 'dilarang'), isFalse);

      for (final drug in drugs) {
        expect((drug['peringatan'] as String).trim(), isNotEmpty,
            reason: 'peringatan must be non-empty for ${drug['id']}');
        expect(drug['nomor_izin'], isNull);
        expect(drug['status_izin'], 'belum_diverifikasi');
        expect(drug.containsKey('phi_hari'), isTrue);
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
      expect(aka003['phi_hari'], 14);

      expect(cacheService.getCachedDrugsVersion(), DrugRepository.catalogVersion);

      // Memory cache path also returns 39 without BAK-001
      final fromMemory = await repo.fetchDrugs();
      expect(fromMemory.length, 39);
      expect(fromMemory.any((d) => d['id'] == 'BAK-001'), isFalse);
    });

    test('invalidates legacy unversioned Hive cache and reloads 39 safe drugs',
        () async {
      await cacheService.saveDrugsData([
        {
          'id': 'BAK-001',
          'nama': 'Agrimycin 15 WP',
          'kategori': 'Bakterisida',
          'status_izin': 'dilarang',
          'peringatan': 'old warning',
        },
      ]);
      expect(cacheService.getCachedDrugsVersion(), isNull);
      expect(
        cacheService.getCachedDrugs(
            expectedVersion: DrugRepository.catalogVersion),
        isNull,
      );

      final repo = DrugRepository(cacheService: cacheService);
      final drugs = await repo.fetchDrugs();

      expect(drugs.length, 39);
      expect(drugs.any((d) => d['id'] == 'BAK-001'), isFalse);
      expect(cacheService.getCachedDrugsVersion(), DrugRepository.catalogVersion);
    });

    test('invalidates stale version 2 cache even when offline mode is active',
        () async {
      await cacheService.saveDrugsData(
        [
          {
            'id': 'BAK-001',
            'nama': 'Agrimycin 15 WP',
            'kategori': 'Bakterisida',
            'peringatan': 'old v2 warning',
          },
          {
            'id': 'STALE-V2',
            'nama': 'Stale Product',
            'kategori': 'Insektisida',
            'peringatan': 'old warning',
          },
        ],
        catalogVersion: 2,
      );
      await cacheService.setOfflineMode(true);

      final repo = DrugRepository(cacheService: cacheService);
      final drugs = await repo.fetchDrugs();

      expect(drugs.length, 39);
      expect(drugs.any((d) => d['id'] == 'BAK-001'), isFalse);
      expect(drugs.any((d) => d['id'] == 'STALE-V2'), isFalse);
      expect(cacheService.getCachedDrugsVersion(), DrugRepository.catalogVersion);
    });

    test(
        'excludes BAK-001 on Hive cache and offline mode paths for current catalogVersion',
        () async {
      await cacheService.saveDrugsData(
        [
          {
            'id': 'BAK-001',
            'nama': 'Agrimycin 15 WP',
            'kategori': 'Bakterisida',
            'status_izin': 'dilarang',
            'peringatan': 'Prohibited',
          },
          {
            'id': 'CACHED-1',
            'nama': 'Cached Product',
            'kategori': 'Organik',
            'organik': true,
            'status_izin': 'belum_diverifikasi',
            'phi_hari': null,
            'peringatan': 'Simpan di tempat sejuk.',
          },
        ],
        catalogVersion: DrugRepository.catalogVersion,
      );

      // Normal Hive cache path
      final repo = DrugRepository(
        cacheService: cacheService,
        assetBundle: _ThrowingAssetBundle(),
      );
      final drugs = await repo.fetchDrugs();
      expect(drugs.length, 1);
      expect(drugs.first['id'], 'CACHED-1');
      expect(drugs.any((d) => d['id'] == 'BAK-001'), isFalse);

      // Offline mode path with forceRefresh
      await cacheService.setOfflineMode(true);
      final offlineRepo = DrugRepository(
        cacheService: cacheService,
        assetBundle: _ThrowingAssetBundle(),
      );
      final offlineDrugs = await offlineRepo.fetchDrugs(forceRefresh: true);
      expect(offlineDrugs.length, 1);
      expect(offlineDrugs.first['id'], 'CACHED-1');
      expect(offlineDrugs.any((d) => d['id'] == 'BAK-001'), isFalse);
    });

    test('never serves stale version 2 cache on error path', () async {
      await cacheService.saveDrugsData(
        [
          {
            'id': 'BAK-001',
            'nama': 'Agrimycin 15 WP',
            'kategori': 'Bakterisida',
            'peringatan': 'stale v2',
          },
        ],
        catalogVersion: 2,
      );

      final repo = DrugRepository(
        cacheService: cacheService,
        assetBundle: _ThrowingAssetBundle(),
      );

      await expectLater(repo.fetchDrugs(), throwsA(isA<StateError>()));
    });

    test('excludes BAK-001 on error fallback path when version 3 cache exists',
        () async {
      await cacheService.saveDrugsData(
        [
          {
            'id': 'BAK-001',
            'nama': 'Agrimycin 15 WP',
            'kategori': 'Bakterisida',
            'status_izin': 'dilarang',
            'peringatan': 'Prohibited',
          },
          {
            'id': 'SAFE-V3',
            'nama': 'Safe Product',
            'kategori': 'Fungisida',
            'status_izin': 'belum_diverifikasi',
            'phi_hari': 7,
            'peringatan': 'Interval pra-panen 7 hari.',
          },
        ],
        catalogVersion: DrugRepository.catalogVersion,
      );

      final repo = DrugRepository(
        cacheService: cacheService,
        assetBundle: _ThrowingAssetBundle(),
      );

      // forceRefresh skips step 1 & 2, throws in step 4, falls back to step 5 (error path)
      final drugs = await repo.fetchDrugs(forceRefresh: true);
      expect(drugs.length, 1);
      expect(drugs.first['id'], 'SAFE-V3');
      expect(drugs.any((d) => d['id'] == 'BAK-001'), isFalse);
    });

    test('DrugCatalogLoader routes through DrugRepository and excludes BAK-001',
        () async {
      final repo = DrugRepository(cacheService: cacheService);
      final catalog = await DrugCatalogLoader.loadCatalog(drugRepository: repo);

      expect(catalog.length, 39);
      expect(catalog.any((d) => d['id'] == 'BAK-001'), isFalse);
      final org001 = catalog.firstWhere((d) => d['id'] == 'ORG-001');
      expect(org001['organik'], isTrue);
      expect(org001['peringatan'], isNotEmpty);
    });
  });

  group('Shared pathogen-typed disease matcher', () {
    final testCases = <({
      String crop,
      String rawLabel,
      String displayName,
      PathogenType expectedPathogen,
      Set<String> allowedCategories,
      bool expectEmpty,
    })>[
      // ── Tomat (9 non-healthy) ──
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Bacterial_spot',
        displayName: 'Bacterial Spot (Bercak Bakteri)',
        expectedPathogen: PathogenType.bacteria,
        allowedCategories: {'Bakterisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Early_blight',
        displayName: 'Early Blight (Hawar Awal / Alternaria)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Late_blight',
        displayName: 'Late Blight (Hawar Lambat / Phytophthora)',
        expectedPathogen: PathogenType.oomycete,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Leaf_Mold',
        displayName: 'Leaf Mold (Jamur Daun)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: true,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Septoria_leaf_spot',
        displayName: 'Septoria Leaf Spot (Bercak Daun Septoria)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Spider_mites_Two_spotted_spider_mite',
        displayName: 'Spider Mites (Tungau Laba-laba)',
        expectedPathogen: PathogenType.mite,
        allowedCategories: {'Akarisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Target_Spot',
        displayName: 'Target Spot (Bercak Target)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: true,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Yellow_Leaf_Curl_Virus',
        displayName: 'Tomato Yellow Leaf Curl Virus (Virus Kuning Keriting)',
        expectedPathogen: PathogenType.virus,
        allowedCategories: const <String>{},
        expectEmpty: true,
      ),
      (
        crop: 'Tomat',
        rawLabel: 'Tomato_Mosaic_virus',
        displayName: 'Tomato Mosaic Virus (Virus Mosaik)',
        expectedPathogen: PathogenType.virus,
        allowedCategories: const <String>{},
        expectEmpty: true,
      ),

      // ── Padi (8 non-healthy) ──
      (
        crop: 'Padi',
        rawLabel: 'brown spot',
        displayName: 'Brown Spot (Bercak Cokelat)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Padi',
        rawLabel: 'leaf blast',
        displayName: 'Leaf Blast (Blas Daun)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Padi',
        rawLabel: 'leaf scald',
        displayName: 'Leaf Scald (Gosong Daun / Hawar Pelepah Daun)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: true,
      ),
      (
        crop: 'Padi',
        rawLabel: 'narrow brown leaf spot',
        displayName: 'Narrow Brown Spot (Bercak Cokelat Sempit)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Padi',
        rawLabel: 'neck_blast',
        displayName: 'Neck Blast (Blas Leher / Patah Leher)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Padi',
        rawLabel: 'rice hispa',
        displayName: 'Hispa (Hama Hispa Daun Padi)',
        expectedPathogen: PathogenType.insect,
        allowedCategories: {'Insektisida', 'Organik'},
        expectEmpty: true,
      ),
      (
        crop: 'Padi',
        rawLabel: 'bacterial leaf blight',
        displayName: 'Hawar Daun Bakteri',
        expectedPathogen: PathogenType.bacteria,
        allowedCategories: {'Bakterisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Padi',
        rawLabel: 'sheath blight',
        displayName: 'Hawar Pelepah',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),

      // ── Teh (7 non-healthy) ──
      (
        crop: 'Teh',
        rawLabel: 'anthracnose',
        displayName: 'Anthracnose (Antraknosa)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Teh',
        rawLabel: 'algal leaf',
        displayName: 'Algal Leaf Spot (Bercak Daun Alga)',
        expectedPathogen: PathogenType.algae,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: true,
      ),
      (
        crop: 'Teh',
        rawLabel: 'bird eye spot',
        displayName: 'Bird Eye Spot (Bercak Mata Burung)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Teh',
        rawLabel: 'brown blight',
        displayName: 'Brown Blight (Hawar Cokelat)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Teh',
        rawLabel: 'red leaf spot',
        displayName: 'Red Leaf Spot (Bercak Daun Merah)',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: true,
      ),
      (
        crop: 'Teh',
        rawLabel: 'gray light',
        displayName: 'Gray Blight',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: false,
      ),
      (
        crop: 'Teh',
        rawLabel: 'white spot',
        displayName: 'Bercak Putih',
        expectedPathogen: PathogenType.fungus,
        allowedCategories: {'Fungisida', 'Organik'},
        expectEmpty: true,
      ),
    ];

    test(
        'table-driven coverage for all 24 supported disease classes (raw & display labels)',
        () async {
      final repo = DrugRepository(cacheService: cacheService);
      final scannerBloc = ScannerBloc(drugRepository: repo);
      addTearDown(scannerBloc.close);

      for (final tc in testCases) {
        final rawProfile = DrugRepository.classifyDisease(
          plantType: tc.crop,
          diseaseLabels: [tc.rawLabel],
        );
        final displayProfile = DrugRepository.classifyDisease(
          plantType: tc.crop,
          diseaseLabels: [tc.displayName],
        );

        expect(rawProfile, isNotNull,
            reason: 'Missing profile for raw label ${tc.crop}:${tc.rawLabel}');
        expect(displayProfile, isNotNull,
            reason:
                'Missing profile for display label ${tc.crop}:${tc.displayName}');
        expect(rawProfile!.pathogenType, tc.expectedPathogen);
        expect(displayProfile!.pathogenType, tc.expectedPathogen);
        expect(rawProfile.canonicalId, displayProfile.canonicalId);

        final byRaw = await repo.recommendDrugs(
          plantType: tc.crop,
          diseaseLabels: [tc.rawLabel],
        );
        final byDisplay = await repo.recommendDrugs(
          plantType: tc.crop,
          diseaseLabels: [tc.displayName],
        );
        final byScanner = await scannerBloc.getRecommendedDrugsForTesting(
          plantType: tc.crop,
          finalLabel: tc.displayName,
          searchName: tc.displayName,
          rawLabel: tc.rawLabel,
        );

        // Scanner and History (display name) must return the exact same drug IDs
        expect(
          byRaw.map((d) => d['id']).toList(),
          equals(byDisplay.map((d) => d['id']).toList()),
          reason: 'Raw vs display mismatch for ${tc.crop}:${tc.rawLabel}',
        );
        expect(
          byScanner.map((d) => d['id']).toList(),
          equals(byDisplay.map((d) => d['id']).toList()),
          reason: 'Scanner vs history mismatch for ${tc.crop}:${tc.displayName}',
        );

        if (tc.expectEmpty) {
          expect(byRaw, isEmpty,
              reason: '${tc.crop}:${tc.rawLabel} should return empty list');
        } else {
          expect(byRaw, isNotEmpty,
              reason: '${tc.crop}:${tc.rawLabel} should match catalog drugs');
        }

        for (final drug in byRaw) {
          expect(drug['id'], isNot('BAK-001'));
          expect(drug['status_izin'], isNot('dilarang'));
          expect(tc.allowedCategories, contains(drug['kategori']),
              reason:
                  'Incompatible category ${drug['kategori']} for ${tc.crop}:${tc.rawLabel}');
          if (tc.expectedPathogen == PathogenType.bacteria) {
            expect(drug['kategori'], isNot('Fungisida'),
                reason: 'Never return Fungisida for bacterial diseases');
          }
          if (tc.crop == 'Padi') {
            final active = (drug['bahan_aktif'] as String).toLowerCase();
            expect(active, isNot(contains('klorpirifos')));
            expect(active, isNot(contains('metomil')));
          }
        }
      }
    });

    test('returns empty list for unknown, unsupported crop, and healthy labels',
        () async {
      final repo = DrugRepository(cacheService: cacheService);

      expect(
        await repo.recommendDrugs(
            plantType: 'Tomat', diseaseLabels: ['Unknown Mystery Disease']),
        isEmpty,
      );
      expect(
        await repo.recommendDrugs(
            plantType: 'Mangga', diseaseLabels: ['anthracnose']),
        isEmpty,
      );
      expect(
        await repo.recommendDrugs(
            plantType: 'Tomat', diseaseLabels: ['Tomato_healthy', 'Sehat']),
        isEmpty,
      );
      expect(
        await repo.recommendDrugs(
            plantType: 'Padi', diseaseLabels: ['Tidak Terdeteksi']),
        isEmpty,
      );
      expect(
        await repo.recommendDrugs(
            plantType: 'Padi', diseaseLabels: ['Tidak Diketahui']),
        isEmpty,
      );
    });

    test('parsePhiHari returns null for zero, negative, or invalid values and positive int otherwise',
        () {
      expect(DrugRepository.parsePhiHari(null), isNull);
      expect(DrugRepository.parsePhiHari(0), isNull);
      expect(DrugRepository.parsePhiHari(-1), isNull);
      expect(DrugRepository.parsePhiHari(-14), isNull);
      expect(DrugRepository.parsePhiHari(0.0), isNull);
      expect(DrugRepository.parsePhiHari(-2.5), isNull);
      expect(DrugRepository.parsePhiHari('0'), isNull);
      expect(DrugRepository.parsePhiHari('-5'), isNull);
      expect(DrugRepository.parsePhiHari('abc'), isNull);
      expect(DrugRepository.parsePhiHari(''), isNull);

      expect(DrugRepository.parsePhiHari(7), equals(7));
      expect(DrugRepository.parsePhiHari('14'), equals(14));
      expect(DrugRepository.parsePhiHari(7.0), equals(7));
    });

    test('Gemini Vision prompt includes disease_code, exact plant_type instruction, and closed list of canonicalId values per crop',
        () {
      final prompt = PestScannerService.buildGeminiVisionPrompt();
      expect(prompt, contains('"disease_code": null'));
      expect(prompt, contains('`plant_type`'));
      expect(prompt, contains('`Tomat`, `Padi`, atau `Teh`'));
      for (final profile in DrugRepository.supportedDiseaseProfiles) {
        expect(
          prompt,
          contains(profile.canonicalId),
          reason: 'Gemini Vision prompt must include ${profile.canonicalId}',
        );
      }
    });

    test('validates disease_code against registry and crop, prioritizing valid code over free text',
        () async {
      final repo = DrugRepository(cacheService: cacheService);

      // Valid disease_code for matching crop works even when free-text label is unrecognized
      final byValidCode = await repo.recommendDrugs(
        plantType: 'Tomat',
        diseaseCode: 'tomato_late_blight',
        diseaseLabels: ['Gejala bercak tidak standar dari AI'],
      );
      expect(
        byValidCode.map((d) => d['id']).toSet(),
        equals({
          'FNG-001',
          'FNG-002',
          'FNG-005',
          'FNG-008',
          'FNG-011',
          'FNG-015',
          'ORG-002',
        }),
      );

      // Crop mismatch must be rejected
      expect(
        DrugRepository.resolveDiseaseCode(
          plantType: 'Padi',
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );
      expect(
        await repo.recommendDrugs(
          plantType: 'Padi',
          diseaseCode: 'tomato_late_blight',
          diseaseLabels: const [],
        ),
        isEmpty,
      );

      // Unknown disease_code must be rejected
      expect(
        DrugRepository.resolveDiseaseCode(
          plantType: 'Tomat',
          diseaseCode: 'non_existent_code',
        ),
        isNull,
      );
      expect(
        await repo.recommendDrugs(
          plantType: 'Tomat',
          diseaseCode: 'non_existent_code',
          diseaseLabels: const ['Penyakit Tidak Dikenal'],
        ),
        isEmpty,
      );
    });

    test('matches normalized labels and Indonesian aliases with expected drug IDs',
        () async {
      final repo = DrugRepository(cacheService: cacheService);

      // 'Busuk Daun (Phytophthora infestans)' -> Tomat Late Blight
      final lateBlight = await repo.recommendDrugs(
        plantType: 'Tomat',
        diseaseLabels: ['Busuk Daun (Phytophthora infestans)'],
      );
      expect(
        lateBlight.map((d) => d['id']).toSet(),
        equals({
          'FNG-001',
          'FNG-002',
          'FNG-005',
          'FNG-008',
          'FNG-011',
          'FNG-015',
          'ORG-002',
        }),
      );

      // 'Blas Padi' -> Padi Leaf Blast
      final blasPadi = await repo.recommendDrugs(
        plantType: 'Padi',
        diseaseLabels: ['Blas Padi'],
      );
      expect(
        blasPadi.map((d) => d['id']).toSet(),
        equals({'FNG-004', 'FNG-009', 'FNG-012', 'FNG-013', 'FNG-014'}),
      );

      // 'Hawar Daun Bakteri' and parenthetical scientific form -> Padi Bacterial Leaf Blight
      final hdb = await repo.recommendDrugs(
        plantType: 'Padi',
        diseaseLabels: ['Hawar Daun Bakteri'],
      );
      expect(
        hdb.map((d) => d['id']).toSet(),
        equals({'BAK-002', 'BAK-003', 'ORG-005'}),
      );
      final hdbParen = await repo.recommendDrugs(
        plantType: 'Padi',
        diseaseLabels: ['Hawar Daun Bakteri (Xanthomonas oryzae)'],
      );
      expect(
        hdbParen.map((d) => d['id']).toSet(),
        equals({'BAK-002', 'BAK-003', 'ORG-005'}),
      );

      // 'Tungau Merah' -> Tomat Spider Mites
      final tungauMerah = await repo.recommendDrugs(
        plantType: 'Tomat',
        diseaseLabels: ['Tungau Merah'],
      );
      expect(
        tungauMerah.map((d) => d['id']).toSet(),
        equals({'AKA-001', 'AKA-002', 'AKA-003', 'AKA-004', 'AKA-005'}),
      );

      // Additional expected drug ID assertions across crops
      final bacterialSpot = await repo.recommendDrugs(
        plantType: 'Tomat',
        diseaseLabels: ['Tomato_Bacterial_spot'],
      );
      expect(bacterialSpot.map((d) => d['id']).toSet(), equals({'BAK-002'}));

      final sheathBlight = await repo.recommendDrugs(
        plantType: 'Padi',
        diseaseLabels: ['Hawar_Pelepah'],
      );
      expect(
        sheathBlight.map((d) => d['id']).toSet(),
        equals({'FNG-004', 'FNG-012', 'FNG-013', 'ORG-002', 'ORG-005'}),
      );

      final teaAnthracnose = await repo.recommendDrugs(
        plantType: 'Teh',
        diseaseLabels: ['Antraknosa'],
      );
      expect(
        teaAnthracnose.map((d) => d['id']).toSet(),
        equals({'FNG-003', 'FNG-006', 'FNG-007'}),
      );
    });

    test('returns empty for ambiguous labels matching more than one disease or loose tokens',
        () async {
      final repo = DrugRepository(cacheService: cacheService);

      // Slash-separated conflict: Busuk Daun (Late Blight) / Bercak Bakteri (Bacterial Spot)
      expect(
        await repo.recommendDrugs(
          plantType: 'Tomat',
          diseaseLabels: ['Busuk Daun / Bercak Bakteri'],
        ),
        isEmpty,
      );

      // Slash-separated partial match: Layu Bakteri (unknown) / Bercak Bakteri (known) -> null
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Layu Bakteri / Bercak Bakteri'],
        ),
        isNull,
      );

      // Comma-separated partial match -> null
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Layu Bakteri, Bercak Bakteri'],
        ),
        isNull,
      );

      // Slash-separated conflict on Padi: Blas Daun / Hawar Pelepah
      expect(
        await repo.recommendDrugs(
          plantType: 'Padi',
          diseaseLabels: ['Blas Daun / Hawar Pelepah'],
        ),
        isEmpty,
      );

      // Combined name where ALL parts match the same disease still succeeds
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Padi',
          diseaseLabels: ['Blas Leher / Patah Leher'],
        )?.canonicalId,
        equals('rice_neck_blast'),
      );

      // Conflicting multiple candidate labels
      expect(
        await repo.recommendDrugs(
          plantType: 'Tomat',
          diseaseLabels: ['Tomato_Early_blight', 'Tomato_Late_blight'],
        ),
        isEmpty,
      );

      // Loose tokens and genus-only names must NOT match
      for (final label in const [
        'Hawar Daun',
        'Phytophthora',
        'Xanthomonas',
        'Alternaria',
        'Septoria',
        'Corynespora',
      ]) {
        expect(
          await repo.recommendDrugs(
            plantType: 'Tomat',
            diseaseLabels: [label],
          ),
          isEmpty,
          reason: 'Expected empty for Tomat label "$label"',
        );
      }
      expect(
        await repo.recommendDrugs(
          plantType: 'Padi',
          diseaseLabels: ['Bercak'],
        ),
        isEmpty,
      );
      expect(
        await repo.recommendDrugs(
          plantType: 'Teh',
          diseaseLabels: ['Colletotrichum'],
        ),
        isEmpty,
      );
    });

    test('covers all mandatory classification rules (A)-(E) and edge cases',
        () {
      // 1. Tomat | Tomato Yellow Leaf Curl Virus | tomato_late_blight => null
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Tomato Yellow Leaf Curl Virus'],
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );

      // 2. Tomat | Bercak Bakteri | tomato_late_blight => null
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Bercak Bakteri'],
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );

      // 3. Tomat | Tanaman Sehat | tomato_late_blight => null (plus Daun Sehat & undetected)
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Tanaman Sehat'],
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Daun Sehat'],
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Tidak Terdeteksi'],
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );

      // Unknown virus disease_name with non-virus disease_code => null
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Penyakit Virus Daun Tidak Dikenal'],
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );

      // 4. Tanaman Padi | Blas Padi | null => rice_leaf_blast
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tanaman Padi',
          diseaseLabels: ['Blas Padi'],
        )?.canonicalId,
        equals('rice_leaf_blast'),
      );

      // 5. Padi (Oryza sativa) | Blas Padi | rice_leaf_blast => rice_leaf_blast
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Padi (Oryza sativa)',
          diseaseLabels: ['Blas Padi'],
          diseaseCode: 'rice_leaf_blast',
        )?.canonicalId,
        equals('rice_leaf_blast'),
      );

      // 6. Rice | Blas Padi | null => rice_leaf_blast
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Rice',
          diseaseLabels: ['Blas Padi'],
        )?.canonicalId,
        equals('rice_leaf_blast'),
      );

      // Additional plant_type normalization checks
      expect(DrugRepository.normalizePlantType('Tomato'), equals('tomat'));
      expect(DrugRepository.normalizePlantType('Daun Tomat'), equals('tomat'));
      expect(
        DrugRepository.normalizePlantType('Tomat (Solanum lycopersicum)'),
        equals('tomat'),
      );
      expect(DrugRepository.normalizePlantType('Tea'), equals('teh'));
      expect(
        DrugRepository.normalizePlantType('Tanaman Teh (Camellia sinensis)'),
        equals('teh'),
      );

      // 7. Padi | Busuk Pelepah | null => null (keep Hawar Pelepah)
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Padi',
          diseaseLabels: ['Busuk Pelepah'],
        ),
        isNull,
      );
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Padi',
          diseaseLabels: ['Hawar Pelepah'],
        )?.canonicalId,
        equals('rice_sheath_blight'),
      );

      // 8. Padi | Blas Leher (Pyricularia oryzae) | null => rice_neck_blast
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Padi',
          diseaseLabels: ['Blas Leher (Pyricularia oryzae)'],
        )?.canonicalId,
        equals('rice_neck_blast'),
      );

      // 9. Tomat | Busuk Akar (Phytophthora) | null => null
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Busuk Akar (Phytophthora)'],
        ),
        isNull,
      );

      // 10. Tomat | Layu Bakteri / Bercak Bakteri | null => null
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Layu Bakteri / Bercak Bakteri'],
        ),
        isNull,
      );

      // 11. Tomat | Busuk Daun (Phytophthora infestans) | null => tomato_late_blight
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Busuk Daun (Phytophthora infestans)'],
        )?.canonicalId,
        equals('tomato_late_blight'),
      );

      // Content inside parentheses must NOT be used for matching
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['(Busuk Daun)'],
        ),
        isNull,
      );
    });

    test('case 12: unrecognized disease_name with valid disease_code resolves to canonical displayName and preserves Scanner/History parity',
        () async {
      final repo = DrugRepository(cacheService: cacheService);
      final scannerBloc = ScannerBloc(drugRepository: repo);
      addTearDown(scannerBloc.close);

      // Direct classification succeeds via disease_code
      final classified = DrugRepository.classifyDisease(
        plantType: 'Tomat',
        diseaseLabels: ['Gejala tidak standar'],
        diseaseCode: 'tomato_late_blight',
      );
      expect(classified?.canonicalId, equals('tomato_late_blight'));

      // Display & saved name is replaced with canonical displayName
      final savedDiseaseName = DrugRepository.resolveDisplayDiseaseName(
        plantType: 'Tomat',
        diseaseName: 'Gejala tidak standar',
        diseaseCode: 'tomato_late_blight',
      );
      expect(savedDiseaseName, equals(classified!.displayName));

      // Scanner drug recommendations
      final scannerDrugs = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Tomat',
        finalLabel: savedDiseaseName,
        searchName: savedDiseaseName,
        rawLabel: 'Gejala tidak standar',
        diseaseCode: 'tomato_late_blight',
      );

      // Simulate saving to DB (no disease_code column) and reloading as PredictionHistory
      final savedMap = {
        'id': 'hist-12',
        'user_id': 'user-1',
        'image_url': 'https://example.com/tomato.jpg',
        'plant_type': 'Tomat',
        'disease': savedDiseaseName,
        'confidence': 0.88,
        'severity': 'Pending',
        'created_at': DateTime(2026, 12, 30).toIso8601String(),
        'status': 'Success',
      };
      final reloadedHistory = PredictionHistory.fromMap(savedMap);

      // History drug recommendations (without disease_code)
      final historyDrugs = await repo.recommendDrugs(
        plantType: reloadedHistory.plantType,
        diseaseLabels: [reloadedHistory.disease],
      );

      expect(scannerDrugs, isNotEmpty);
      expect(
        historyDrugs.map((d) => d['id']).toList(),
        equals(scannerDrugs.map((d) => d['id']).toList()),
      );
    });

    test('case 13: canonical displayName of EVERY disease in registry maps back to that same disease',
        () {
      for (final profile in DrugRepository.supportedDiseaseProfiles) {
        final classified = DrugRepository.classifyDisease(
          plantType: profile.crop,
          diseaseLabels: [profile.displayName],
        );
        expect(
          classified,
          isNotNull,
          reason:
              'Canonical displayName "${profile.displayName}" for ${profile.canonicalId} must classify',
        );
        expect(
          classified!.canonicalId,
          equals(profile.canonicalId),
          reason:
              'Canonical displayName "${profile.displayName}" must map back to ${profile.canonicalId}',
        );
      }
    });

    test('conflicting disease_name and disease_code resolve to Diagnosis Belum Pasti with scan/history parity (cases 1-3)',
        () async {
      final repo = DrugRepository(cacheService: cacheService);
      final scannerBloc = ScannerBloc(drugRepository: repo);
      addTearDown(scannerBloc.close);

      final conflictCases = [
        (
          plantType: 'Tomat',
          diseaseName: 'Busuk Daun',
          diseaseCode: 'tomato_bacterial_spot',
        ),
        (
          plantType: 'Tomat',
          diseaseName: 'Bercak Bakteri',
          diseaseCode: 'tomato_late_blight',
        ),
        (
          plantType: 'Tomat',
          diseaseName: 'Tomato Yellow Leaf Curl Virus',
          diseaseCode: 'tomato_late_blight',
        ),
        (
          plantType: 'Tomat',
          diseaseName: 'Penyakit Virus Daun Tidak Dikenal',
          diseaseCode: 'tomato_late_blight',
        ),
      ];

      for (final tc in conflictCases) {
        final resolvedName = DrugRepository.resolveDisplayDiseaseName(
          plantType: tc.plantType,
          diseaseName: tc.diseaseName,
          diseaseCode: tc.diseaseCode,
        );
        expect(
          resolvedName,
          equals(DrugRepository.uncertainDiagnosisLabel),
          reason:
              'Expected Diagnosis Belum Pasti for ${tc.plantType} | ${tc.diseaseName} | ${tc.diseaseCode}',
        );

        // classifyDisease for Diagnosis Belum Pasti must ALWAYS return null even if disease_code is provided
        expect(
          DrugRepository.classifyDisease(
            plantType: tc.plantType,
            diseaseLabels: [resolvedName],
            diseaseCode: tc.diseaseCode,
          ),
          isNull,
        );
        expect(
          DrugRepository.classifyDisease(
            plantType: tc.plantType,
            diseaseLabels: [resolvedName],
          ),
          isNull,
        );
        expect(
          DrugRepository.isViralDisease(
            plantType: tc.plantType,
            diseaseLabels: [resolvedName],
            diseaseCode: tc.diseaseCode,
          ),
          isFalse,
        );

        final scannerDrugs = await scannerBloc.getRecommendedDrugsForTesting(
          plantType: tc.plantType,
          finalLabel: resolvedName,
          searchName: resolvedName,
          rawLabel: tc.diseaseName,
          diseaseCode: tc.diseaseCode,
        );
        final historyDrugs = await repo.recommendDrugs(
          plantType: tc.plantType,
          diseaseLabels: [resolvedName],
        );

        expect(scannerDrugs, isEmpty);
        expect(historyDrugs, isEmpty);
      }
    });

    test('non-conflicting, null-code, and cross-crop code cases remain unchanged with scan/history parity (cases 4-6)',
        () async {
      final repo = DrugRepository(cacheService: cacheService);
      final scannerBloc = ScannerBloc(drugRepository: repo);
      addTearDown(scannerBloc.close);

      final expectedIds = {
        'FNG-001',
        'FNG-002',
        'FNG-005',
        'FNG-008',
        'FNG-011',
        'FNG-015',
        'ORG-002',
      };

      // Case 4: Tomat | Busuk Daun | tomato_late_blight
      // Case 5: Tomat | Busuk Daun | null
      // Case 6: Tomat | Busuk Daun | rice_leaf_blast (other crop code ignored)
      for (final code in <String?>[
        'tomato_late_blight',
        null,
        'rice_leaf_blast',
      ]) {
        final resolvedName = DrugRepository.resolveDisplayDiseaseName(
          plantType: 'Tomat',
          diseaseName: 'Busuk Daun',
          diseaseCode: code,
        );
        expect(resolvedName, equals('Busuk Daun'));

        final scannerDrugs = await scannerBloc.getRecommendedDrugsForTesting(
          plantType: 'Tomat',
          finalLabel: resolvedName,
          searchName: resolvedName,
          rawLabel: 'Busuk Daun',
          diseaseCode: code,
        );
        final historyDrugs = await repo.recommendDrugs(
          plantType: 'Tomat',
          diseaseLabels: [resolvedName],
        );

        expect(scannerDrugs.map((d) => d['id']).toSet(), equals(expectedIds));
        expect(
          historyDrugs.map((d) => d['id']).toList(),
          equals(scannerDrugs.map((d) => d['id']).toList()),
        );
      }
    });

    test('negative healthy forms are NOT healthy while Tanaman Sehat stays healthy (cases 7-8)',
        () {
      const negativeForms = [
        'tidak sehat',
        'Tidak Sehat',
        'kurang sehat',
        'belum sehat',
        'bukan sehat',
        'not healthy',
        'unhealthy',
        'Tanaman Tidak Sehat',
        'Daun Kurang Sehat',
        'Plant Not Healthy',
        'Tomato_Unhealthy',
      ];

      for (final label in negativeForms) {
        expect(
          DrugRepository.isHealthyLabel(label),
          isFalse,
          reason: '"$label" must NOT be treated as healthy',
        );
        expect(
          DrugRepository.isHealthyOrUndetectedLabel(label),
          isFalse,
          reason: '"$label" must NOT be treated as healthy or undetected',
        );
      }

      // Case 7: Tomat | Tidak Sehat | tomato_late_blight => tomato_late_blight
      final classified = DrugRepository.classifyDisease(
        plantType: 'Tomat',
        diseaseLabels: ['Tidak Sehat'],
        diseaseCode: 'tomato_late_blight',
      );
      expect(classified?.canonicalId, equals('tomato_late_blight'));
      expect(
        DrugRepository.resolveDisplayDiseaseName(
          plantType: 'Tomat',
          diseaseName: 'Tidak Sehat',
          diseaseCode: 'tomato_late_blight',
        ),
        equals(classified!.displayName),
      );

      // Case 8: Tomat | Tanaman Sehat | tomato_late_blight => null and healthy
      expect(DrugRepository.isHealthyLabel('Tanaman Sehat'), isTrue);
      expect(DrugRepository.isHealthyOrUndetectedLabel('Tanaman Sehat'), isTrue);
      expect(
        DrugRepository.classifyDisease(
          plantType: 'Tomat',
          diseaseLabels: ['Tanaman Sehat'],
          diseaseCode: 'tomato_late_blight',
        ),
        isNull,
      );
      expect(
        DrugRepository.resolveDisplayDiseaseName(
          plantType: 'Tomat',
          diseaseName: 'Tanaman Sehat',
          diseaseCode: 'tomato_late_blight',
        ),
        equals('Tanaman Sehat'),
      );
    });
  });
}
