import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/core/services/app_logger.dart';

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
  final String displayName;
  final PathogenType pathogenType;
  final List<String> aliases;
  final List<String> keywords;

  const DiseaseProfile({
    required this.crop,
    required this.canonicalId,
    required this.displayName,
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
  static const String uncertainDiagnosisLabel = 'Diagnosis Belum Pasti';

  static final RegExp _negativeHealthyPattern = RegExp(
    r'\b(?:tidak|kurang|belum|bukan)\s+sehat\b|\bnot\s+healthy\b|\bunhealthy\b',
  );

  /// Data deskripsi dan penanganan standar saat diagnosis belum pasti
  /// karena hasil deteksi tidak konsisten (tidak merekomendasikan pestisida).
  static Map<String, dynamic> buildUncertainDiagnosisPestData() {
    return <String, dynamic>{
      'nama_penyakit': uncertainDiagnosisLabel,
      'deskripsi_penyakit':
          'Hasil deteksi tidak konsisten sehingga penyakit belum dapat dipastikan.',
      'penanganan':
          'Silakan foto ulang daun tanaman dengan jelas atau konsultasikan ke petugas penyuluh pertanian (PPL) setempat sebelum mengambil tindakan.',
    };
  }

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
      displayName: 'Bacterial Spot (Bercak Bakteri)',
      pathogenType: PathogenType.bacteria,
      aliases: [
        'tomato_bacterial_spot',
        'bacterial spot (bercak bakteri)',
        'bacterial spot',
        'bercak bakteri',
        'bercak daun bakteri',
        'bercak bakteri tomat',
        'xanthomonas campestris',
      ],
      keywords: [
        'bercak bakteri',
        'xanthomonas',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_early_blight',
      displayName: 'Early Blight (Hawar Awal / Alternaria)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_early_blight',
        'early blight (hawar awal / alternaria)',
        'early blight',
        'hawar awal',
        'hawar daun awal',
        'bercak kering',
        'bercak daun awal',
        'alternaria solani',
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
      displayName: 'Late Blight (Hawar Lambat / Phytophthora)',
      pathogenType: PathogenType.oomycete,
      aliases: [
        'tomato_late_blight',
        'late blight (hawar lambat / phytophthora)',
        'late blight',
        'hawar lambat',
        'hawar daun lambat',
        'busuk daun',
        'busuk daun tomat',
        'phytophthora infestans',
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
      displayName: 'Leaf Mold (Jamur Daun)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_leaf_mold',
        'leaf mold (jamur daun)',
        'leaf mold',
        'jamur daun',
        'jamur daun tomat',
        'kapang daun',
        'passalora fulva',
        'fulvia fulva',
        'cladosporium fulvum',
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
      displayName: 'Septoria Leaf Spot (Bercak Daun Septoria)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_septoria_leaf_spot',
        'septoria leaf spot (bercak daun septoria)',
        'septoria leaf spot',
        'bercak daun septoria',
        'bercak septoria',
        'septoria lycopersici',
      ],
      keywords: [
        'septoria',
      ],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_spider_mites',
      displayName: 'Spider Mites (Tungau Laba-laba)',
      pathogenType: PathogenType.mite,
      aliases: [
        'tomato_spider_mites_two_spotted_spider_mite',
        'spider mites (tungau laba-laba)',
        'spider mites',
        'two spotted spider mite',
        'tungau laba-laba',
        'tungau merah',
        'tungau',
        'hama tungau',
        'tetranychus urticae',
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
      displayName: 'Target Spot (Bercak Target)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'tomato_target_spot',
        'target spot (bercak target)',
        'target spot',
        'bercak target',
        'bercak target tomat',
        'corynespora cassiicola',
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
      displayName: 'Tomato Yellow Leaf Curl Virus (Virus Kuning Keriting)',
      pathogenType: PathogenType.virus,
      aliases: [
        'tomato_yellow_leaf_curl_virus',
        'tomato yellow leaf curl virus (virus kuning keriting)',
        'tomato yellow leaf curl virus',
        'virus kuning keriting',
        'virus kuning',
        'keriting kuning',
        'daun keriting kuning',
        'tylcv',
      ],
      keywords: [],
    ),
    DiseaseProfile(
      crop: 'tomat',
      canonicalId: 'tomato_mosaic_virus',
      displayName: 'Tomato Mosaic Virus (Virus Mosaik)',
      pathogenType: PathogenType.virus,
      aliases: [
        'tomato_mosaic_virus',
        'tomato mosaic virus (virus mosaik)',
        'tomato mosaic virus',
        'virus mosaik',
        'virus mosaik tomat',
        'mosaik tomat',
        'tmv',
      ],
      keywords: [],
    ),

    // ── PADI ─────────────────────────────────────────────────────────────────
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_brown_spot',
      displayName: 'Brown Spot (Bercak Cokelat)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'brown spot',
        'brown_spot',
        'brown spot (bercak cokelat)',
        'bercak cokelat',
        'bercak coklat',
        'bercak daun cokelat',
        'bercak daun coklat',
        'bercak cokelat padi',
        'bipolaris oryzae',
        'helminthosporium oryzae',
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
      displayName: 'Leaf Blast (Blas Daun)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'leaf blast',
        'leaf_blast',
        'leaf blast (blas daun)',
        'blas daun',
        'blast daun',
        'blas padi',
        'penyakit blas',
        'blas',
        'pyricularia oryzae',
        'magnaporthe oryzae',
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
      displayName: 'Leaf Scald (Gosong Daun / Hawar Pelepah Daun)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'leaf scald',
        'leaf_scald',
        'leaf scald (gosong daun / hawar pelepah daun)',
        'gosong daun',
        'gosong daun padi',
        'microdochium oryzae',
        'monographella albescens',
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
      displayName: 'Narrow Brown Spot (Bercak Cokelat Sempit)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'narrow brown leaf spot',
        'narrow_brown_leaf_spot',
        'narrow brown spot',
        'narrow brown spot (bercak cokelat sempit)',
        'bercak cokelat sempit',
        'bercak coklat sempit',
        'bercak daun cokelat sempit',
        'cercospora janseana',
        'cercospora oryzae',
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
      displayName: 'Neck Blast (Blas Leher / Patah Leher)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'neck_blast',
        'neck blast',
        'neck blast (blas leher / patah leher)',
        'blas leher',
        'blas leher padi',
        'patah leher',
        'patah leher padi',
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
      displayName: 'Hispa (Hama Hispa Daun Padi)',
      pathogenType: PathogenType.insect,
      aliases: [
        'rice hispa',
        'rice_hispa',
        'hispa',
        'hispa (hama hispa daun padi)',
        'hama hispa daun padi',
        'hama hispa',
        'hispa padi',
        'dicladispa armigera',
      ],
      keywords: [
        'hispa',
        'dicladispa',
      ],
    ),
    DiseaseProfile(
      crop: 'padi',
      canonicalId: 'rice_bacterial_leaf_blight',
      displayName: 'Hawar Daun Bakteri',
      pathogenType: PathogenType.bacteria,
      aliases: [
        'bacterial leaf blight',
        'bacterial_leaf_blight',
        'hawar daun bakteri',
        'hawar daun bakteri padi',
        'bacterial leaf blight (hawar daun bakteri)',
        'kresek',
        'penyakit kresek',
        'xanthomonas oryzae',
        'blb',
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
      displayName: 'Hawar Pelepah',
      pathogenType: PathogenType.fungus,
      aliases: [
        'sheath blight',
        'sheath_blight',
        'hawar pelepah',
        'hawar pelepah padi',
        'sheath blight (hawar pelepah)',
        'rhizoctonia solani',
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
      displayName: 'Anthracnose (Antraknosa)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'anthracnose',
        'anthracnose (antraknosa)',
        'antraknosa',
        'antraknosa teh',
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
      displayName: 'Algal Leaf Spot (Bercak Daun Alga)',
      pathogenType: PathogenType.algae,
      aliases: [
        'algal leaf',
        'algal_leaf',
        'algal leaf spot',
        'algal_leaf_spot',
        'algal leaf spot (bercak daun alga)',
        'bercak daun alga',
        'bercak alga',
        'karat merah teh',
        'cephaleuros virescens',
      ],
      keywords: [
        'alga',
        'cephaleuros',
      ],
    ),
    DiseaseProfile(
      crop: 'teh',
      canonicalId: 'tea_bird_eye_spot',
      displayName: 'Bird Eye Spot (Bercak Mata Burung)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'bird eye spot',
        'bird_eye_spot',
        'bird eye spot (bercak mata burung)',
        'bercak mata burung',
        'bercak mata burung teh',
        'cercospora theae',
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
      displayName: 'Brown Blight (Hawar Cokelat)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'brown blight',
        'brown_blight',
        'brown blight (hawar cokelat)',
        'hawar cokelat',
        'hawar coklat',
        'hawar cokelat teh',
        'bercak cokelat teh',
        'bercak coklat teh',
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
      displayName: 'Red Leaf Spot (Bercak Daun Merah)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'red leaf spot',
        'red_leaf_spot',
        'red leaf spot (bercak daun merah)',
        'bercak daun merah',
        'bercak merah',
        'bercak daun merah teh',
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
      displayName: 'Gray Blight (Hawar Kelabu)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'gray light',
        'gray_light',
        'gray blight',
        'gray_blight',
        'hawar kelabu',
        'hawar kelabu teh',
        'bercak kelabu',
        'pestalotiopsis theae',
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
      displayName: 'White Spot (Bercak Putih)',
      pathogenType: PathogenType.fungus,
      aliases: [
        'white spot',
        'white_spot',
        'bercak putih',
        'bercak putih teh',
        'phyllosticta theaefolia',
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
  /// Mengembalikan null untuk nilai 0, negatif, atau tidak valid.
  static int? parsePhiHari(dynamic value) {
    if (value == null) return null;
    int? parsed;
    if (value is int) {
      parsed = value;
    } else if (value is num) {
      parsed = value.toInt();
    } else {
      parsed = int.tryParse(value.toString().trim());
    }
    if (parsed == null || parsed <= 0) return null;
    return parsed;
  }

  /// Normalisasi status_izin dengan default 'belum_diverifikasi'.
  static String normalizeStatusIzin(dynamic value) {
    if (value == null) return statusUnverified;
    final text = value.toString().trim().toLowerCase();
    return text.isEmpty ? statusUnverified : text;
  }

  /// Daftar tertutup canonicalId per tanaman untuk prompt Gemini Vision & validasi.
  static Map<String, List<String>> get supportedDiseaseCodesByCrop {
    final map = <String, List<String>>{};
    for (final profile in supportedDiseaseProfiles) {
      map.putIfAbsent(profile.crop, () => []).add(profile.canonicalId);
    }
    return map;
  }

  /// Normalisasi label penyakit (huruf kecil, tangani spasi, underscore, tanda hubung, tanda kurung).
  static String normalizeDiseaseLabel(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[_/\-]+'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Normalisasi nama tanaman ke kunci kanonik ('tomat', 'padi', 'teh').
  /// Menghapus nama ilmiah di dalam tanda kurung dan awalan 'tanaman'/'daun'.
  static String normalizePlantType(String plantType) {
    final withoutParens = plantType.replaceAll(RegExp(r'\([^)]*\)'), ' ');
    var normalized = normalizeDiseaseLabel(withoutParens);
    if (normalized.isEmpty) return '';

    var changed = true;
    while (changed) {
      changed = false;
      for (final prefix in const ['tanaman ', 'daun ']) {
        if (normalized.startsWith(prefix)) {
          normalized = normalized.substring(prefix.length).trim();
          changed = true;
        }
      }
    }

    switch (normalized) {
      case 'tomat':
      case 'tomato':
        return 'tomat';
      case 'padi':
      case 'rice':
        return 'padi';
      case 'teh':
      case 'tea':
        return 'teh';
      default:
        return normalized;
    }
  }

  /// Validasi disease_code terhadap registry penyakit dan kecocokan tanaman.
  /// Mengembalikan null jika kosong, tidak terdaftar, atau tidak cocok dengan tanaman.
  static DiseaseProfile? resolveDiseaseCode({
    required String plantType,
    required String? diseaseCode,
  }) {
    final crop = normalizePlantType(plantType);
    final code = diseaseCode?.trim().toLowerCase() ?? '';
    if (crop.isEmpty || code.isEmpty) return null;

    for (final profile in supportedDiseaseProfiles) {
      if (profile.canonicalId == code) {
        return profile.crop == crop ? profile : null;
      }
    }
    return null;
  }

  /// Mengembalikan true jika label menandakan diagnosis belum pasti.
  static bool isUncertainDiagnosisLabel(String rawLabel) {
    return normalizeDiseaseLabel(rawLabel) ==
        normalizeDiseaseLabel(uncertainDiagnosisLabel);
  }

  /// Mengembalikan true jika label menandakan tanaman sehat.
  /// Bentuk negatif ('tidak sehat', 'kurang sehat', 'belum sehat', 'bukan sehat',
  /// 'not healthy', 'unhealthy') selalu dianggap TIDAK sehat.
  static bool isHealthyLabel(String rawLabel) {
    final normalized = normalizeDiseaseLabel(rawLabel);
    if (normalized.isEmpty) return false;
    if (_negativeHealthyPattern.hasMatch(normalized)) return false;
    final tokens = normalized.split(' ');
    return tokens.contains('sehat') || tokens.contains('healthy');
  }

  /// Mengembalikan true jika label menandakan tanaman sehat atau tidak terdeteksi/diketahui.
  static bool isHealthyOrUndetectedLabel(String rawLabel) {
    if (isHealthyLabel(rawLabel)) return true;
    final normalized = normalizeDiseaseLabel(rawLabel);
    if (normalized.isEmpty) return false;
    return normalized == 'tidak terdeteksi' || normalized == 'tidak diketahui';
  }

  static bool _containsVirusWord(String rawLabel) {
    final normalized = normalizeDiseaseLabel(rawLabel);
    if (normalized.isEmpty) return false;
    return normalized.split(' ').contains('virus');
  }

  static Set<DiseaseProfile> _matchExactAlias(
    List<DiseaseProfile> cropProfiles,
    String normalizedCandidate,
  ) {
    if (normalizedCandidate.isEmpty) return const {};
    final matches = <DiseaseProfile>{};
    for (final profile in cropProfiles) {
      for (final alias in profile.aliases) {
        if (normalizeDiseaseLabel(alias) == normalizedCandidate) {
          matches.add(profile);
          break;
        }
      }
    }
    return matches;
  }

  static ({DiseaseProfile? profile, bool isAmbiguous}) _matchSingleLabel(
    String crop,
    String rawLabel,
  ) {
    final cropProfiles =
        supportedDiseaseProfiles.where((p) => p.crop == crop).toList();
    if (cropProfiles.isEmpty) {
      return (profile: null, isAmbiguous: false);
    }

    // Hanya nama DI LUAR tanda kurung yang menentukan kecocokan;
    // isi di dalam tanda kurung tidak digunakan untuk mencocokkan dan tidak menyebabkan ambiguitas.
    final outside = rawLabel.replaceAll(RegExp(r'\([^)]*\)'), ' ').trim();
    if (outside.isEmpty) {
      return (profile: null, isAmbiguous: false);
    }

    // Nama gabungan yang dipisah '/' atau ',': SEMUA bagian harus cocok ke penyakit yang sama.
    if (outside.contains('/') || outside.contains(',')) {
      final parts = outside
          .split(RegExp(r'[/,]'))
          .map((p) => normalizeDiseaseLabel(p))
          .where((p) => p.isNotEmpty)
          .toList();
      if (parts.isEmpty) {
        return (profile: null, isAmbiguous: false);
      }

      final partProfiles = <DiseaseProfile>{};
      for (final part in parts) {
        final matches = _matchExactAlias(cropProfiles, part);
        if (matches.length != 1) {
          return (profile: null, isAmbiguous: true);
        }
        partProfiles.add(matches.first);
      }

      if (partProfiles.length != 1) {
        return (profile: null, isAmbiguous: true);
      }
      return (profile: partProfiles.first, isAmbiguous: false);
    }

    final normalizedOutside = normalizeDiseaseLabel(outside);
    if (normalizedOutside.isEmpty) {
      return (profile: null, isAmbiguous: false);
    }

    final matches = _matchExactAlias(cropProfiles, normalizedOutside);
    if (matches.length > 1) {
      return (profile: null, isAmbiguous: true);
    }
    if (matches.length == 1) {
      return (profile: matches.first, isAmbiguous: false);
    }
    return (profile: null, isAmbiguous: false);
  }

  /// Cari profil penyakit eksplisit berdasarkan tanaman, disease_code opsional,
  /// dan daftar label kandidat.
  /// - Label sehat/tidak terdeteksi selalu mengalahkan disease_code (return null).
  /// - disease_name tetap dicocokkan meski disease_code diberikan; konflik atau ambigu -> null.
  /// - Kata 'virus' pada disease_name dengan disease_code non-virus -> null.
  /// - disease_code hanya dipakai sendiri bila disease_name tidak dikenali.
  static DiseaseProfile? classifyDisease({
    required String plantType,
    required List<String> diseaseLabels,
    String? diseaseCode,
  }) {
    final crop = normalizePlantType(plantType);
    if (crop.isEmpty) return null;

    // 1. Sehat / tidak terdeteksi / diagnosis belum pasti selalu mengalahkan disease_code.
    for (final label in diseaseLabels) {
      if (isHealthyOrUndetectedLabel(label) ||
          isUncertainDiagnosisLabel(label)) {
        return null;
      }
    }

    // 2. Selalu cocokkan diseaseLabels terlebih dahulu (hanya bagian luar kurung).
    final matchedProfiles = <DiseaseProfile>{};
    for (final rawLabel in diseaseLabels) {
      if (rawLabel.trim().isEmpty) continue;
      final result = _matchSingleLabel(crop, rawLabel);
      if (result.isAmbiguous) {
        return null;
      }
      if (result.profile != null) {
        matchedProfiles.add(result.profile!);
      }
    }

    if (matchedProfiles.length > 1) {
      return null;
    }

    final labelProfile =
        matchedProfiles.length == 1 ? matchedProfiles.first : null;

    // 3. Rekonsiliasi dengan disease_code (bila diberikan & valid untuk tanaman).
    final byCode = resolveDiseaseCode(
      plantType: plantType,
      diseaseCode: diseaseCode,
    );

    if (byCode != null) {
      // Jika disease_name mengandung kata 'virus' sementara disease_code bukan virus -> null.
      if (byCode.pathogenType != PathogenType.virus &&
          diseaseLabels.any(_containsVirusWord)) {
        return null;
      }

      if (labelProfile != null) {
        return labelProfile.canonicalId == byCode.canonicalId ? byCode : null;
      }

      // disease_name tidak dikenali (dan bukan sehat/ambigu/konflik virus) -> pakai disease_code.
      return byCode;
    }

    return labelProfile;
  }

  /// Menyelesaikan nama penyakit untuk ditampilkan dan disimpan ke riwayat.
  /// Jika [diseaseName] tidak dikenali oleh registry namun [diseaseCode] valid
  /// dan berhasil diklasifikasikan, kembalikan `displayName` kanonik dari registry
  /// agar `classifyDisease` mengenalinya kembali saat dimuat dari riwayat.
  static String resolveDisplayDiseaseName({
    required String plantType,
    required String diseaseName,
    String? diseaseCode,
  }) {
    final trimmedName = diseaseName.trim();
    if (trimmedName.isEmpty) {
      final profile = classifyDisease(
        plantType: plantType,
        diseaseLabels: const [],
        diseaseCode: diseaseCode,
      );
      return profile?.displayName ?? diseaseName;
    }

    if (isHealthyOrUndetectedLabel(trimmedName)) {
      return diseaseName;
    }

    if (isUncertainDiagnosisLabel(trimmedName)) {
      return uncertainDiagnosisLabel;
    }

    final byNameOnly = classifyDisease(
      plantType: plantType,
      diseaseLabels: [trimmedName],
    );
    final byCode = resolveDiseaseCode(
      plantType: plantType,
      diseaseCode: diseaseCode,
    );
    final resolved = classifyDisease(
      plantType: plantType,
      diseaseLabels: [trimmedName],
      diseaseCode: diseaseCode,
    );

    if (byCode != null &&
        resolved == null &&
        (byNameOnly != null ||
            (_containsVirusWord(trimmedName) &&
                byCode.pathogenType != PathogenType.virus))) {
      return uncertainDiagnosisLabel;
    }

    if (byNameOnly != null) {
      return diseaseName;
    }

    if (resolved != null) {
      return resolved.displayName;
    }

    return diseaseName;
  }

  /// Mengembalikan true jika penyakit yang terdeteksi disebabkan oleh virus.
  static bool isViralDisease({
    required String plantType,
    required List<String> diseaseLabels,
    String? diseaseCode,
  }) {
    if (diseaseLabels.any(isHealthyOrUndetectedLabel) ||
        diseaseLabels.any(isUncertainDiagnosisLabel)) {
      return false;
    }
    final profile = classifyDisease(
      plantType: plantType,
      diseaseLabels: diseaseLabels,
      diseaseCode: diseaseCode,
    );
    if (profile != null) {
      return profile.pathogenType == PathogenType.virus;
    }
    return diseaseLabels.any(_containsVirusWord);
  }

  /// Filter katalog obat secara sinkron berdasarkan tanaman, tipe patogen,
  /// kategori yang diizinkan, dan kata kunci sasaran eksplisit.
  /// Tidak ada fallback tanaman-saja: jika tidak ada yang cocok, kembalikan [].
  static List<Map<String, dynamic>> matchDrugsForDisease({
    required List<Map<String, dynamic>> catalog,
    required String plantType,
    required List<String> diseaseLabels,
    String? diseaseCode,
  }) {
    final profile = classifyDisease(
      plantType: plantType,
      diseaseLabels: diseaseLabels,
      diseaseCode: diseaseCode,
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
    String? diseaseCode,
  }) async {
    final profile = classifyDisease(
      plantType: plantType,
      diseaseLabels: diseaseLabels,
      diseaseCode: diseaseCode,
    );
    if (profile == null || profile.pathogenType == PathogenType.virus) {
      return const [];
    }

    final catalog = await fetchDrugs();
    return matchDrugsForDisease(
      catalog: catalog,
      plantType: plantType,
      diseaseLabels: diseaseLabels,
      diseaseCode: diseaseCode,
    );
  }

  List<Map<String, dynamic>>? _readCachedDrugs({int? expectedVersion}) {
    try {
      return _cacheService.getCachedDrugs(expectedVersion: expectedVersion);
    } catch (e) {
      AppLogger().warning('DrugRepository', 'Cache read unavailable', e);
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
      AppLogger().warning('DrugRepository', 'Cache write unavailable', e);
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
        AppLogger().debug(
          'DrugRepository',
          'Loaded ${filtered.length} drugs from Hive cache',
        );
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
        AppLogger().debug(
          'DrugRepository',
          'Offline mode active, loaded ${filtered.length} drugs from cache',
        );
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
      AppLogger().debug(
        'DrugRepository',
        'Loaded ${drugs.length} drugs from asset & saved to Hive cache',
      );
      return drugs;
    } catch (e) {
      AppLogger().warning('DrugRepository', 'DrugRepository error', e);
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
