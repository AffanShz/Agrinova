import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:agrinova/core/services/cache_service.dart';

/// Jenis patogen atau organisme pengganggu tanaman (OPT) untuk menentukan
/// kategori produk yang boleh direkomendasikan.
enum PathogenType {
  fungus,
  oomycete,
  bacteria,
  virus,
  insect,
  mite,
  algae,
}

/// Profil penyakit terstruktur yang memetakan label model / nama tampilan
/// ke jenis patogen dan kata kunci sasaran eksplisit pada katalog obat.
class DiseaseProfile {
  final String crop;
  final String canonicalId;
  final PathogenType pathogenType;
  final List<String> aliases;
  final List<String> keywords;

  const DiseaseProfile({
    required this.crop,
    required this.canonicalId,
    required this.pathogenType,
    required this.aliases,
    required this.keywords,
  });
}

/// Repository untuk mengelola data Obat Tanaman
/// Abstraksi antara BLoC dan datasource (asset JSON lokal & local Hive cache)
class DrugRepository {
  /// Increment whenever the bundled katalog_obat_tanaman.json changes so
  /// upgraded devices invalidate stale Hive cache entries automatically.
  static const int catalogVersion = 3;

  static const String statusUnverified = 'belum_diverifikasi';
  static const String statusProhibited = 'dilarang';

  /// Kategori produk yang diizinkan untuk tiap jenis patogen.
  /// - Virus tidak dapat disembuhkan pestisida (selalu kosong).
  /// - Bakteri tidak boleh menerima Fungisida.
  static const Map<PathogenType, Set<String>> allowedCategoriesByPathogen = {
    PathogenType.fungus: {'Fungisida', 'Organik'},
    PathogenType.oomycete: {'Fungisida', 'Organik'},
    PathogenType.bacteria: {'Bakterisida', 'Organik'},
    PathogenType.virus: <String>{},
    PathogenType.insect: {'Insektisida', 'Organik'},
    PathogenType.mite: {'Akarisida', 'Organik'},
    PathogenType.algae: {'Fungisida', 'Organik'},
  };

  /// Peta eksplisit seluruh kelas penyakit yang didukung untuk Tomat, Padi, dan Teh.
  /// Menerima label mentah model maupun nama tampilan hasil pemetaan.
  static const List<DiseaseProfile> supportedDiseaseProfiles = [
    // ── TOMAT ────────────────────────────────────────────────────────────────
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_bacterial_spot',
      pathogenType: PathogenType.bacteria,
      aliases: [
        'tomato_bacterial_spot',
        'bacterial spot (bercak bakteri)',
        'bacterial spot',
        'bercak bakteri',
      ],
      keywords: [
        'bercak bakteri',
        'xanthomonas',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_early_blight',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_early_blight',
        'early blight (hawar awal / alternaria)',
        'early blight',
        'hawar awal',
      ],
      keywords: [
        'alternaria',
        'blight awal',
        'bercak daun awal',
        'early blight',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_late_blight',
      pathogenType: PathogenType.oomycete,
      aliases: [
        'tomato_late_blight',
        'late blight (hawar lambat / phytophthora)',
        'late blight',
        'hawar lambat',
      ],
      keywords: [
        'phytophthora',
        'late blight',
        'hawar lambat',
        'busuk daun',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_leaf_mold',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_leaf_mold',
        'leaf mold (jamur daun)',
        'leaf mold',
        'jamur daun',
      ],
      keywords: [
        'leaf mold',
        'jamur daun',
        'passalora',
        'fulvia',
        'cladosporium',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_septoria_leaf_spot',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_septoria_leaf_spot',
        'septoria leaf spot (bercak daun septoria)',
        'septoria leaf spot',
        'bercak daun septoria',
      ],
      keywords: [
        'septoria',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_spider_mites',
      pathogenType: PathogenType.mite,
      aliases: [
        'tomato_spider_mites_two_spotted_spider_mite',
        'spider mites (tungau laba-laba)',
        'spider mites',
        'tungau laba-laba',
      ],
      keywords: [
        'tungau',
        'tetranychus',
        'spider mite',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_target_spot',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_target_spot',
        'target spot (bercak target)',
        'target spot',
        'bercak target',
      ],
      keywords: [
        'target spot',
        'corynespora',
        'bercak target',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_yellow_leaf_curl_virus',
      pathogenType: PathogenType.virus,
      aliases: [
        'tomato_yellow_leaf_curl_virus',
        'tomato yellow leaf curl virus (virus kuning keriting)',
        'tomato yellow leaf curl virus',
        'virus kuning keriting',
      ],
      keywords: [],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_mosaic_virus',
      pathogenType: PathogenType.virus,
      aliases: [
        'tomato_mosaic_virus',
        'tomato mosaic virus (virus mosaik)',
        'tomato mosaic virus',
        'virus mosaik',
      ],
      keywords: [],
    ),

    // ── PADI ─────────────────────────────────────────────────────────────────
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_brown_spot',
      pathogenType: PathogenType.fungus,
      aliases: [
        'brown spot',
        'brown_spot',
        'brown spot (bercak cokelat)',
        'bercak cokelat',
        'bercak coklat',
      ],
      keywords: [
        'helminthosporium',
        'bipolaris',
        'bercak coklat',
        'bercak cokelat',
        'brown spot',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_leaf_blast',
      pathogenType: PathogenType.fungus,
      aliases: [
        'leaf blast',
        'leaf_blast',
        'leaf blast (blas daun)',
        'blas daun',
      ],
      keywords: [
        'magnaporthe',
        'pyricularia',
        'blas padi',
        'blas daun',
        'blast daun',
        'leaf blast',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_leaf_scald',
      pathogenType: PathogenType.fungus,
      aliases: [
        'leaf scald',
        'leaf_scald',
        'leaf scald (gosong daun / hawar pelepah daun)',
        'gosong daun',
      ],
      keywords: [
        'leaf scald',
        'microdochium',
        'monographella',
        'gosong daun',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_narrow_brown_leaf_spot',
      pathogenType: PathogenType.fungus,
      aliases: [
        'narrow brown leaf spot',
        'narrow_brown_leaf_spot',
        'narrow brown spot',
        'narrow brown spot (bercak cokelat sempit)',
        'bercak cokelat sempit',
      ],
      keywords: [
        'cercospora',
        'narrow brown',
        'bercak cokelat sempit',
        'bercak coklat sempit',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_neck_blast',
      pathogenType: PathogenType.fungus,
      aliases: [
        'neck_blast',
        'neck blast',
        'neck blast (blas leher / patah leher)',
        'blas leher',
        'patah leher',
      ],
      keywords: [
        'magnaporthe',
        'pyricularia',
        'blas padi',
        'blas leher',
        'neck blast',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_hispa',
      pathogenType: PathogenType.insect,
      aliases: [
        'rice hispa',
        'rice_hispa',
        'hispa',
        'hispa (hama hispa daun padi)',
        'hama hispa daun padi',
      ],
      keywords: [
        'hispa',
        'dicladispa',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_bacterial_leaf_blight',
      pathogenType: PathogenType.bacteria,
      aliases: [
        'bacterial leaf blight',
        'bacterial_leaf_blight',
        'hawar daun bakteri',
        'bacterial leaf blight (hawar daun bakteri)',
        'kresek',
      ],
      keywords: [
        'hawar bakteri',
        'hawar daun bakteri',
        'xanthomonas oryzae',
        'kresek',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_sheath_blight',
      pathogenType: PathogenType.fungus,
      aliases: [
        'sheath blight',
        'sheath_blight',
        'hawar pelepah',
        'sheath blight (hawar pelepah)',
      ],
      keywords: [
        'hawar pelepah',
        'rhizoctonia',
        'sheath blight',
      ],
    ),

    // ── TEH ──────────────────────────────────────────────────────────────────
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_anthracnose',
      pathogenType: PathogenType.fungus,
      aliases: [
        'anthracnose',
        'anthracnose (antraknosa)',
        'antraknosa',
      ],
      keywords: [
        'antraknosa',
        'colletotrichum',
        'anthracnose',
      ],
    ),
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_algal_leaf_spot',
      pathogenType: PathogenType.algae,
      aliases: [
        'algal leaf',
        'algal_leaf',
        'algal leaf spot',
        'algal_leaf_spot',
        'algal leaf spot (bercak daun alga)',
        'bercak daun alga',
      ],
      keywords: [
        'alga',
        'cephaleuros',
      ],
    ),
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_bird_eye_spot',
      pathogenType: PathogenType.fungus,
      aliases: [
        'bird eye spot',
        'bird_eye_spot',
        'bird eye spot (bercak mata burung)',
        'bercak mata burung',
      ],
      keywords: [
        'cercospora',
        'bird eye',
        'mata burung',
      ],
    ),
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_brown_blight',
      pathogenType: PathogenType.fungus,
      aliases: [
        'brown blight',
        'brown_blight',
        'brown blight (hawar cokelat)',
        'hawar cokelat',
      ],
      keywords: [
        'colletotrichum',
        'bercak coklat teh',
        'bercak cokelat teh',
        'brown blight',
      ],
    ),
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_red_leaf_spot',
      pathogenType: PathogenType.fungus,
      aliases: [
        'red leaf spot',
        'red_leaf_spot',
        'red leaf spot (bercak daun merah)',
        'bercak daun merah',
      ],
      keywords: [
        'red leaf spot',
        'bercak daun merah',
        'phoma',
      ],
    ),
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_gray_blight',
      pathogenType: PathogenType.fungus,
      aliases: [
        'gray light',
        'gray_light',
        'gray blight',
        'gray_blight',
        'hawar kelabu',
      ],
      keywords: [
        'pestalotiopsis',
        'gray blight',
        'gray light',
        'hawar kelabu',
      ],
    ),
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_white_spot',
      pathogenType: PathogenType.fungus,
      aliases: [
        'white spot',
        'white_spot',
        'bercak putih',
      ],
      keywords: [
        'white spot',
        'phyllosticta',
        'bercak putih',
      ],
    ),
  ];

  final CacheService _cacheService;
  final AssetBundle _assetBundle;
  List<Map<String, dynamic>>? _cachedDrugs;

  DrugRepository({
    CacheService? cacheService,
    AssetBundle? assetBundle,
  })  : _cacheService = cacheService ?? CacheService(),
        _assetBundle = assetBundle ?? rootBundle;

  /// Mengembalikan true jika produk berstatus dilarang (status_izin == 'dilarang').
  static bool isProhibited(Map<String, dynamic> drug) {
    final status = drug['status_izin']?.toString().trim().toLowerCase() ?? '';
    return status == statusProhibited;
  }

  /// Parse phi_hari menjadi integer positif atau null.
  static int? parsePhiHari(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString().trim());
  }

  /// Normalisasi status_izin dengan default 'belum_diverifikasi'.
  static String normalizeStatusIzin(dynamic value) {
    if (value == null) return statusUnverified;
    final text = value.toString().trim().toLowerCase();
    return text.isEmpty ? statusUnverified : text;
  }

  /// Cari profil penyakit eksplisit berdasarkan tanaman dan daftar label kandidat.
  /// Mengembalikan null jika sehat, tidak terdeteksi, atau tidak dikenal.
  static DiseaseProfile? classifyDisease({
    required String plantType,
    required List<String> diseaseLabels,
  }) {
    final crop = plantType.trim().toLowerCase();
    if (crop.isEmpty) return null;

    final normalizedLabels = diseaseLabels
        .map((l) => l.trim().toLowerCase())
        .where((l) => l.isNotEmpty)
        .toList();

    if (normalizedLabels.isEmpty) return null;

    for (final label in normalizedLabels) {
      if (label == 'sehat' ||
          label == 'healthy' ||
          label.contains('healthy') ||
          label == 'tidak terdeteksi') {
        return null;
      }
    }

    for (final label in normalizedLabels) {
      for (final profile in supportedDiseaseProfiles) {
        if (profile.crop != crop) continue;
        if (profile.aliases.contains(label)) {
          return profile;
        }
      }
    }

    return null;
  }

  /// Mengembalikan true jika penyakit yang terdeteksi disebabkan oleh virus.
  static bool isViralDisease({
    required String plantType,
    required List<String> diseaseLabels,
  }) {
    final profile = classifyDisease(
      plantType: plantType,
      diseaseLabels: diseaseLabels,
    );
    if (profile != null) {
      return profile.pathogenType == PathogenType.virus;
    }
    return diseaseLabels.any((l) => l.toLowerCase().contains('virus'));
  }

  /// Filter katalog obat secara sinkron berdasarkan tanaman, tipe patogen,
  /// kategori yang diizinkan, dan kata kunci sasaran eksplisit.
  /// Tidak ada fallback tanaman-saja: jika tidak ada yang cocok, kembalikan [].
  static List<Map<String, dynamic>> matchDrugsForDisease({
    required List<Map<String, dynamic>> catalog,
    required String plantType,
    required List<String> diseaseLabels,
  }) {
    final profile = classifyDisease(
      plantType: plantType,
      diseaseLabels: diseaseLabels,
    );
    if (profile == null) return const [];

    if (profile.pathogenType == PathogenType.virus) {
      return const [];
    }

    final allowedCategories =
        allowedCategoriesByPathogen[profile.pathogenType] ?? const <String>{};
    if (allowedCategories.isEmpty || profile.keywords.isEmpty) {
      return const [];
    }

    final results = <Map<String, dynamic>>[];

    for (final entry in catalog) {
      if (isProhibited(entry)) continue;

      final category = entry['kategori']?.toString().trim() ?? '';
      if (!allowedCategories.contains(category)) continue;

      final tanamanRaw = entry['tanaman'];
      bool matchCrop = false;
      if (tanamanRaw is List) {
        matchCrop = tanamanRaw
            .any((t) => t.toString().trim().toLowerCase() == profile.crop);
      } else if (tanamanRaw != null) {
        matchCrop = tanamanRaw.toString().trim().toLowerCase() == profile.crop;
      }
      if (!matchCrop) continue;

      final sasaranRaw = entry['sasaran'];
      final sasaranText = sasaranRaw is List
          ? sasaranRaw.map((e) => e.toString().toLowerCase()).join(' | ')
          : sasaranRaw?.toString().toLowerCase() ?? '';
      if (sasaranText.isEmpty) continue;

      final matchKeyword =
          profile.keywords.any((kw) => sasaranText.contains(kw));
      if (!matchKeyword) continue;

      results.add(Map<String, dynamic>.from(entry));
    }

    return results;
  }

  /// Metode rekomendasi bersama untuk ScannerBloc dan HistoryDetailScreen.
  Future<List<Map<String, dynamic>>> recommendDrugs({
    required String plantType,
    required List<String> diseaseLabels,
  }) async {
    final profile = classifyDisease(
      plantType: plantType,
      diseaseLabels: diseaseLabels,
    );
    if (profile == null || profile.pathogenType == PathogenType.virus) {
      return const [];
    }

    final catalog = await fetchDrugs();
    return matchDrugsForDisease(
      catalog: catalog,
      plantType: plantType,
      diseaseLabels: diseaseLabels,
    );
  }

  List<Map<String, dynamic>>? _readCachedDrugs({int? expectedVersion}) {
    try {
      return _cacheService.getCachedDrugs(expectedVersion: expectedVersion);
    } catch (e) {
      debugPrint('DrugRepository: Cache read unavailable: $e');
      return null;
    }
  }

  bool _readOfflineMode() {
    try {
      return _cacheService.getOfflineMode();
    } catch (_) {
      return false;
    }
  }

  Future<void> _writeCachedDrugs(List<Map<String, dynamic>> drugs) async {
    try {
      await _cacheService.saveDrugsData(
        drugs,
        catalogVersion: catalogVersion,
      );
    } catch (e) {
      debugPrint('DrugRepository: Cache write unavailable: $e');
    }
  }

  Map<String, dynamic> _normalizeDrug(Map<String, dynamic> raw) {
    final drug = Map<String, dynamic>.from(raw);
    drug['nama'] = drug['nama'] ?? drug['nama_obat'] ?? '';
    drug['kategori'] = drug['kategori'] ?? '-';
    drug['produsen'] = drug['produsen'] ?? '-';
    drug['bahan_aktif'] = drug['bahan_aktif'] ?? '-';
    drug['dosis'] = drug['dosis'] ?? '-';
    drug['deskripsi'] = drug['deskripsi'] ?? '-';
    drug['cara_pakai'] = drug['cara_pakai'] ?? '-';
    drug['peringatan'] = _safeString(drug['peringatan'], fallback: '');
    drug['sasaran'] = drug['sasaran'] ?? [];
    drug['tanaman'] = drug['tanaman'] ?? [];
    drug['organik'] = drug['kategori'] == 'Organik';
    drug['gambar_url'] = _safeString(
      drug['gambar_url'],
      fallback: _placeholderImageForCategory(drug['kategori'].toString()),
    );
    final rawNomorIzin = drug['nomor_izin'];
    drug['nomor_izin'] = (rawNomorIzin == null ||
            rawNomorIzin.toString().trim().isEmpty)
        ? null
        : rawNomorIzin.toString().trim();
    drug['status_izin'] = normalizeStatusIzin(drug['status_izin']);
    drug['phi_hari'] = parsePhiHari(drug['phi_hari']);
    return drug;
  }

  List<Map<String, dynamic>> _normalizeAndFilter(
    List<Map<String, dynamic>> drugs,
  ) {
    return drugs
        .map(_normalizeDrug)
        .where((drug) => !isProhibited(drug))
        .toList();
  }

  /// Fetch semua data obat (dari memory, cache Hive, atau asset JSON).
  /// Produk berstatus `dilarang` selalu disaring pada setiap jalur return.
  Future<List<Map<String, dynamic>>> fetchDrugs({
    bool forceRefresh = false,
  }) async {
    // 1. Memory cache
    if (!forceRefresh && _cachedDrugs != null) {
      final filtered = _normalizeAndFilter(_cachedDrugs!);
      _cachedDrugs = filtered;
      return filtered;
    }

    // 2. Cek Hive cache jika tidak force refresh (harus cocok dengan catalogVersion)
    if (!forceRefresh) {
      final cached = _readCachedDrugs(expectedVersion: catalogVersion);
      if (cached != null && cached.isNotEmpty) {
        final filtered = _normalizeAndFilter(cached);
        _cachedDrugs = filtered;
        debugPrint(
            'DrugRepository: Loaded ${filtered.length} drugs from Hive cache');
        return filtered;
      }
    }

    // 3. Cek offline mode (tetap gunakan versi katalog yang cocok; jika usang, muat ulang dari asset lokal)
    final offlineMode = _readOfflineMode();
    if (offlineMode) {
      final cached = _readCachedDrugs(expectedVersion: catalogVersion);
      if (cached != null && cached.isNotEmpty) {
        final filtered = _normalizeAndFilter(cached);
        _cachedDrugs = filtered;
        debugPrint(
            'DrugRepository: Offline mode active, loaded ${filtered.length} drugs from cache');
        return filtered;
      }
    }

    // 4. Load dari asset katalog_obat_tanaman.json
    try {
      final jsonString =
          await _assetBundle.loadString('katalog_obat_tanaman.json');
      final data = jsonDecode(jsonString) as List<dynamic>;

      final drugs = _normalizeAndFilter(
        data.map((item) => Map<String, dynamic>.from(item as Map)).toList(),
      );

      // Simpan ke Hive cache bersama catalogVersion
      await _writeCachedDrugs(drugs);

      _cachedDrugs = drugs;
      debugPrint(
          'DrugRepository: Loaded ${drugs.length} drugs from asset & saved to Hive cache');
      return drugs;
    } catch (e) {
      debugPrint('DrugRepository error: $e');
      final cached = _readCachedDrugs(expectedVersion: catalogVersion);
      if (cached != null && cached.isNotEmpty) {
        final filtered = _normalizeAndFilter(cached);
        _cachedDrugs = filtered;
        return filtered;
      }
      rethrow;
    }
  }

  String _safeString(dynamic value, {String fallback = '-'}) {
    if (value == null) return fallback;
    final text = value.toString().trim();
    return text.isEmpty ? fallback : text;
  }

  String _placeholderImageForCategory(String category) {
    switch (category) {
      case 'Insektisida':
        return 'https://images.unsplash.com/photo-1518655048521-f130df041f66?auto=format&fit=crop&q=80&w=400';
      case 'Fungisida':
        return 'https://images.unsplash.com/photo-1501004318641-b39e6451bec6?auto=format&fit=crop&q=80&w=400';
      case 'Bakterisida':
        return 'https://images.unsplash.com/photo-1556228720-1fae7f6a9b6b?auto=format&fit=crop&q=80&w=400';
      case 'Akarisida':
        return 'https://images.unsplash.com/photo-1519389950473-47ba0277781c?auto=format&fit=crop&q=80&w=400';
      case 'Organik':
        return 'https://images.unsplash.com/photo-1447175008436-054170c2e979?auto=format&fit=crop&q=80&w=400';
      default:
        return 'https://images.unsplash.com/photo-1501004318641-b39e6451bec6?auto=format&fit=crop&q=80&w=400';
    }
  }
}
