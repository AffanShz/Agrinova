import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../data/datasources/pest_scanner_service.dart';
import '../../../data/datasources/pest_services.dart';
import '../../../data/datasources/local_onnx_service.dart';
import '../../../data/repositories/drug_repository.dart';
import 'scanner_event.dart';
import 'scanner_state.dart';
import 'package:agrinova/core/services/app_logger.dart';

class ScannerBloc extends Bloc<ScannerEvent, ScannerState> {
  final ImagePicker _picker;
  final PestScannerService _scannerService;
  final bool _ownsScannerService;
  final PestService _pestService;
  final LocalOnnxService _localOnnxService;
  final DrugRepository _drugRepository;

  /// Hanya 3 jenis tanaman yang didukung model penyakit.
  static const List<String> supportedPlants = ['Tomat', 'Padi', 'Teh'];

  String _currentPlantType = 'Tomat';

  ScannerBloc({
    DrugRepository? drugRepository,
    PestScannerService? scannerService,
    PestService? pestService,
    LocalOnnxService? localOnnxService,
    ImagePicker? picker,
  })  : _picker = picker ?? ImagePicker(),
        _ownsScannerService = scannerService == null,
        _scannerService = scannerService ?? PestScannerService(),
        _pestService = pestService ?? PestService(),
        _localOnnxService = localOnnxService ?? LocalOnnxService(),
        _drugRepository = drugRepository ?? DrugRepository(),
        super(const ScannerInitial()) {
    on<ScanWithSelectedPlant>(_onScanWithSelectedPlant);
    on<ScanWithAutoDetect>(_onScanWithAutoDetect);
    on<ScanWithLocalOnnx>(_onScanWithLocalOnnx);
    on<ResetScanner>(_onResetScanner);
    on<SetPlantType>(_onSetPlantType);
  }

  @override
  Future<void> close() {
    if (_ownsScannerService) {
      _scannerService.dispose();
    }
    return super.close();
  }

  void _onSetPlantType(SetPlantType event, Emitter<ScannerState> emit) {
    if (!supportedPlants.contains(event.plantType)) return;
    _currentPlantType = event.plantType;
    emit(ScannerInitial(selectedPlantType: _currentPlantType));
  }

  // ─── Alur MANUAL ──────────────────────────────────────────────────────────
  Future<void> _onScanWithSelectedPlant(
      ScanWithSelectedPlant event, Emitter<ScannerState> emit) async {
    final imagePath = await _pickImage(event.source, emit);
    if (imagePath == null) return;

    await _analyzeDisease(
      emit,
      imagePath: imagePath,
      plantType: _currentPlantType,
    );
  }

  // ─── Alur LOKAL (ONNX on-device, tanpa internet) ────────────────────────────
  /// Satu-satunya model lokal saat ini: tomato.onnx. Jika tanaman yang
  /// dipilih bukan Tomat, tolak dengan pesan agar pengguna tahu alasannya.
  Future<void> _onScanWithLocalOnnx(
      ScanWithLocalOnnx event, Emitter<ScannerState> emit) async {
    if (_currentPlantType != 'Tomat') {
      emit(const ScannerError(
          'Model lokal saat ini hanya tersedia untuk tanaman Tomat. '
          'Untuk Padi/Teh, gunakan tombol Kamera/Galeri biasa (mode online).'));
      return;
    }

    final imagePath = await _pickImage(event.source, emit);
    if (imagePath == null) return;

    emit(const ScannerLoading(
        message: 'Menjalankan model ONNX di perangkat...'));
    try {
      final result =
          await _localOnnxService.predictTomatoLocal(File(imagePath));

      if (!emit.isDone) {
        emit(
            const ScannerLoading(message: 'Mencari rekomendasi penanganan...'));
      }

      final rawLabel = (result['label'] ?? 'Tidak Terdeteksi').toString();
      final confidence = (result['confidence'] ?? 0.0).toDouble();
      final searchName = _mapLabelToSearchName('Tomat', rawLabel);

      Map<String, dynamic>? pestData;
      if (searchName != 'Sehat' && searchName != 'Tidak Terdeteksi') {
        try {
          pestData = await _pestService.fetchDiseaseDetailByName(
            plantType: 'Tomat',
            name: searchName,
          );
        } catch (e) {
          // Offline: detail DB tidak wajib, hasil model tetap ditampilkan.
          AppLogger().warning('ScannerBloc', 'LocalOnnx: fetch disease detail gagal (non-fatal)', e);
        }
      }

      final finalLabel =
          pestData != null ? pestData['nama_penyakit'] : searchName;

      final drugResult = await _loadRecommendedDrugs(
        plantType: 'Tomat',
        finalLabel: finalLabel,
        searchName: searchName,
        rawLabel: rawLabel,
      );

      // Histori memerlukan cloud URL; skip saat offline agar alur tetap lokal.
      String cloudImageUrl = '';
      try {
        cloudImageUrl = await _pestService.uploadImage(imagePath);
      } catch (e) {
        AppLogger().warning('ScannerBloc', 'LocalOnnx: upload untuk histori gagal (non-fatal)', e);
      }

      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (cloudImageUrl.isNotEmpty && userId != null) {
        try {
          await _pestService.savePredictionHistory({
            'user_id': userId,
            'image_url': cloudImageUrl,
            'plant_type': 'Tomat',
            'disease': finalLabel,
            'confidence': confidence,
            'severity': 'Pending',
            'status': 'Success',
          });
        } catch (e) {
          AppLogger().warning('ScannerBloc', 'LocalOnnx: simpan histori gagal (non-fatal)', e);
        }
      }

      emit(ScannerSuccess(
        imagePath: imagePath,
        cloudImageUrl: cloudImageUrl,
        label: finalLabel,
        confidence: confidence,
        plantType: 'Tomat',
        pestData: pestData,
        recommendedDrugs: drugResult.drugs,
        drugCatalogLoadFailed: drugResult.loadFailed,
      ));
    } on FormatException catch (e) {
      AppLogger().warning('ScannerBloc', 'LocalOnnx image validation failed', e);
      emit(ScannerError(e.message));
    } catch (e) {
      AppLogger().warning('ScannerBloc', 'LocalOnnx inference failed', e);
      emit(const ScannerError(
          'Gagal menjalankan model lokal. Pastikan gambar valid lalu coba lagi.'));
    }
  }

  // ─── Alur AUTO DETEKSI (Menggunakan Gemini Vision AI) ───────────────────────
  Future<void> _onScanWithAutoDetect(
      ScanWithAutoDetect event, Emitter<ScannerState> emit) async {
    final imagePath = await _pickImage(event.source, emit);
    if (imagePath == null) return;

    try {
      emit(const ScannerLoading(message: 'Menghubungkan ke server AI...'));
      await Future.delayed(const Duration(milliseconds: 600));
      if (!emit.isDone) {
        emit(const ScannerLoading(
            message: 'Menganalisis gambar daun tanaman...'));
      }

      final geminiResult =
          await _scannerService.analyzeWithGeminiVision(File(imagePath));
      if (!emit.isDone) {
        emit(const ScannerLoading(message: 'Menyiapkan hasil diagnosa...'));
      }
      final isPlant = geminiResult['is_plant'] == true;

      if (!isPlant) {
        emit(const ScannerError(
            'Gambar tidak terdeteksi sebagai tanaman. Silakan foto ulang tanaman atau daun dengan jelas.'));
        return;
      }

      final detectedPlant =
          (geminiResult['plant_type'] ?? 'Tanaman').toString();
      final diseaseName = (geminiResult['disease_name'] ?? 'Sehat').toString();
      final rawDiseaseCode = geminiResult['disease_code'];
      final diseaseCode =
          (rawDiseaseCode is String && rawDiseaseCode.trim().isNotEmpty)
              ? rawDiseaseCode.trim()
              : null;
      final confidence = (geminiResult['confidence'] is num)
          ? (geminiResult['confidence'] as num).toDouble()
          : 0.90;

      final resolvedDiseaseName = DrugRepository.resolveDisplayDiseaseName(
        plantType: detectedPlant,
        diseaseName: diseaseName,
        diseaseCode: diseaseCode,
      );

      // Upload gambar ke cloud storage (hanya untuk histori)
      String cloudImageUrl = '';
      String? historySaveNotice;
      try {
        cloudImageUrl = await _pestService.uploadImage(imagePath);
      } on FormatException catch (e) {
        AppLogger().warning(
          'ScannerBloc',
          'PestScanner: Upload image for history skipped due to format validation',
          e,
        );
        final lowerMsg = e.message.toLowerCase();
        historySaveNotice = lowerMsg.contains('heic') || lowerMsg.contains('heif')
            ? 'Hasil scan berhasil, namun foto berformat HEIC tidak dapat diunggah/disimpan ke riwayat. Gunakan format JPG, PNG, atau WEBP untuk menyimpan riwayat.'
            : 'Hasil scan berhasil, namun gambar tidak dapat disimpan ke riwayat (${e.message}).';
      } catch (e) {
        AppLogger().warning(
          'ScannerBloc',
          'PestScanner: Upload image for history failed (non-fatal)',
          e,
        );
      }

      // Ambil detail penyakit dari DB jika ada (kecuali sehat atau diagnosis belum pasti)
      final isHealthy = DrugRepository.isHealthyOrUndetectedLabel(diseaseName);
      final isUncertain =
          DrugRepository.isUncertainDiagnosisLabel(resolvedDiseaseName);
      Map<String, dynamic>? supabasePestData;
      if (!isHealthy && !isUncertain) {
        supabasePestData = await _pestService.fetchDiseaseDetailByName(
          plantType: detectedPlant,
          name: resolvedDiseaseName,
        );
      }
      final pestData = buildAutoDetectPestData(
        resolvedDiseaseName: resolvedDiseaseName,
        rawDiseaseName: diseaseName,
        geminiResult: geminiResult,
        supabasePestData: supabasePestData,
      );

      final drugResult = isUncertain
          ? (drugs: const <Map<String, dynamic>>[], loadFailed: false)
          : await _loadRecommendedDrugs(
              plantType: detectedPlant,
              finalLabel: resolvedDiseaseName,
              searchName: resolvedDiseaseName,
              rawLabel: diseaseName,
              diseaseCode: diseaseCode,
            );

      // Simpan histori
      String? userId;
      try {
        userId = Supabase.instance.client.auth.currentUser?.id;
      } catch (_) {
        userId = null;
      }
      if (cloudImageUrl.isNotEmpty && userId != null) {
        await _pestService.savePredictionHistory({
          'user_id': userId,
          'image_url': cloudImageUrl,
          'plant_type': detectedPlant,
          'disease': resolvedDiseaseName,
          'confidence': confidence,
          'severity': 'Pending',
          'status': 'Success',
        });
      }

      emit(ScannerSuccess(
        imagePath: imagePath,
        cloudImageUrl: cloudImageUrl,
        label: resolvedDiseaseName,
        confidence: confidence,
        plantType: detectedPlant,
        pestData: pestData,
        recommendedDrugs: drugResult.drugs,
        drugCatalogLoadFailed: drugResult.loadFailed,
        diseaseCode: isUncertain ? null : diseaseCode,
        historySaveNotice: historySaveNotice,
      ));
    } on FormatException catch (e) {
      AppLogger().warning('ScannerBloc', 'AutoDetect image validation failed', e);
      emit(ScannerError(e.message));
    } on TimeoutException catch (e) {
      AppLogger().warning('ScannerBloc', 'AutoDetect timeout', e);
      emit(const ScannerError(
          'Analisis gambar melebihi batas waktu. Silakan coba lagi.'));
    } catch (e) {
      AppLogger().warning('ScannerBloc', 'ScannerBloc error', e);
      final msg = e.toString().toLowerCase();
      if (msg.contains('koneksi internet') || msg.contains('socket')) {
        emit(const ScannerError(
            'Tidak ada koneksi internet. Periksa jaringan Anda lalu coba lagi.'));
      } else if (msg.contains('429') || msg.contains('terlalu banyak')) {
        emit(const ScannerError(
            'Terlalu banyak permintaan ke server AI. Silakan coba lagi nanti.'));
      } else {
        emit(const ScannerError(
            'Gagal menganalisis gambar tanaman. Silakan foto ulang tanaman atau daun dengan jelas.'));
      }
    }
  }

  /// Ambil gambar; emit state perantara. Mengembalikan path atau null jika batal/gagal.
  Future<String?> _pickImage(
      ImageSource source, Emitter<ScannerState> emit) async {
    try {
      final XFile? image = await _picker.pickImage(
        source: source,
        imageQuality: 50,
        maxWidth: 1080,
        maxHeight: 1080,
      );
      if (image == null) return null;
      emit(ScannerImagePicked(image.path));
      return image.path;
    } catch (e) {
      AppLogger().warning('ScannerBloc', 'Pick image failed', e);
      emit(const ScannerError(
          'Gagal mengambil gambar. Periksa izin kamera atau galeri.'));
      return null;
    }
  }

  /// Upload gambar, jalankan model penyakit sesuai [plantType] (HuggingFace), ambil detail,
  /// simpan histori, dan emit hasil.
  Future<void> _analyzeDisease(
    Emitter<ScannerState> emit, {
    required String imagePath,
    required String plantType,
  }) async {
    emit(const ScannerLoading(
        message: 'Menghubungkan ke model penyakit... (cold-start server)'));

    try {
      // 1. Upload gambar ke Supabase Storage.
      String cloudImageUrl = '';
      try {
        if (!emit.isDone) {
          emit(const ScannerLoading(
              message: 'Mengunggah gambar untuk analisis...'));
        }
        cloudImageUrl = await _pestService.uploadImage(imagePath);
        AppLogger().debug('ScannerBloc', 'PestScanner: Image uploaded to $cloudImageUrl');
      } on FormatException {
        rethrow;
      } catch (e) {
        if (plantType == 'Tomat') {
          AppLogger().warning('ScannerBloc', 'Upload image failed for Tomat', e);
          throw Exception(
              'Gagal mengunggah gambar untuk analisis. Periksa koneksi internet lalu coba lagi.');
        }
        AppLogger().warning(
          'ScannerBloc',
          'PestScanner: Upload gagal (non-fatal untuk $plantType)',
          e,
        );
      }

      // 2. Jalankan model penyakit sesuai jenis tanaman (HuggingFace)
      if (!emit.isDone) {
        emit(ScannerLoading(
            message: 'Menganalisis penyakit tanaman $plantType...'));
      }
      final Map<String, dynamic> result =
          await _runDiseaseModel(plantType, imagePath, cloudImageUrl);

      if (!emit.isDone) {
        emit(
            const ScannerLoading(message: 'Mencari rekomendasi penanganan...'));
      }

      final rawLabel = (result['label'] ?? 'Tidak Terdeteksi').toString();
      final confidence = (result['confidence'] ?? 0.0).toDouble();

      // 3. Map label model -> nama penyakit di DB
      final searchName = _mapLabelToSearchName(plantType, rawLabel);

      // 4. Ambil detail penyakit dari tabel sesuai tanaman
      Map<String, dynamic>? pestData;
      if (searchName != 'Sehat' && searchName != 'Tidak Terdeteksi') {
        pestData = await _pestService.fetchDiseaseDetailByName(
          plantType: plantType,
          name: searchName,
        );
      }

      final finalLabel =
          pestData != null ? pestData['nama_penyakit'] : searchName;

      // 5. Cari obat rekomendasi dari JSON
      final drugResult = await _loadRecommendedDrugs(
        plantType: plantType,
        finalLabel: finalLabel,
        searchName: searchName,
        rawLabel: rawLabel,
      );

      // 6. Simpan histori (hanya jika ada URL gambar dan user login)
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (cloudImageUrl.isNotEmpty && userId != null) {
        await _pestService.savePredictionHistory({
          'user_id': userId,
          'image_url': cloudImageUrl,
          'plant_type': plantType,
          'disease': finalLabel,
          'confidence': confidence,
          'severity': 'Pending',
          'status': 'Success',
        });
      }

      emit(ScannerSuccess(
        imagePath: imagePath,
        cloudImageUrl: cloudImageUrl,
        label: finalLabel,
        confidence: confidence,
        plantType: plantType,
        pestData: pestData,
        recommendedDrugs: drugResult.drugs,
        drugCatalogLoadFailed: drugResult.loadFailed,
      ));
    } on FormatException catch (e) {
      AppLogger().warning('ScannerBloc', 'Disease analysis image validation failed', e);
      emit(ScannerError(e.message));
    } on TimeoutException catch (e) {
      AppLogger().warning('ScannerBloc', 'Disease analysis timeout', e);
      emit(const ScannerError(
          'Koneksi timeout. Server mungkin sedang inisialisasi, silakan coba lagi.'));
    } catch (e) {
      AppLogger().warning('ScannerBloc', 'Disease analysis failed', e);
      final msg = e.toString().toLowerCase();
      if (msg.contains('timeout') || msg.contains('batas waktu')) {
        emit(const ScannerError(
            'Koneksi timeout. Server mungkin sedang inisialisasi, silakan coba lagi.'));
      } else if (msg.contains('koneksi internet') || msg.contains('socket')) {
        emit(const ScannerError(
            'Masalah koneksi internet. Silakan periksa jaringan Anda.'));
      } else if (msg.contains('429') || msg.contains('terlalu banyak')) {
        emit(const ScannerError(
            'Terlalu banyak permintaan ke server AI. Silakan coba lagi nanti.'));
      } else {
        emit(const ScannerError(
            'Terjadi kesalahan saat menganalisis gambar. Silakan coba lagi.'));
      }
    }
  }

  @visibleForTesting
  static Map<String, dynamic>? buildAutoDetectPestData({
    required String resolvedDiseaseName,
    required String rawDiseaseName,
    required Map<String, dynamic> geminiResult,
    Map<String, dynamic>? supabasePestData,
  }) {
    if (DrugRepository.isUncertainDiagnosisLabel(resolvedDiseaseName)) {
      return DrugRepository.buildUncertainDiagnosisPestData();
    }
    if (DrugRepository.isHealthyOrUndetectedLabel(rawDiseaseName)) {
      return null;
    }
    return supabasePestData ??
        {
          'nama_penyakit': resolvedDiseaseName,
          'deskripsi': geminiResult['description'] ??
              'Penyakit terdeteksi melalui AI Gemini Vision.',
          'tindakan': geminiResult['recommendation'] ??
              'Lakukan penanganan dengan obat/pupuk yang sesuai.',
          'pencegahan': geminiResult['prevention'] ??
              'Jaga kebersihan lahan dan pola irigasi.',
        };
  }

  @visibleForTesting
  Future<List<Map<String, dynamic>>> getRecommendedDrugsForTesting({
    required String plantType,
    required String finalLabel,
    required String searchName,
    required String rawLabel,
    String? diseaseCode,
  }) async {
    final result = await _loadRecommendedDrugs(
      plantType: plantType,
      finalLabel: finalLabel,
      searchName: searchName,
      rawLabel: rawLabel,
      diseaseCode: diseaseCode,
    );
    return result.drugs;
  }

  Future<({List<Map<String, dynamic>> drugs, bool loadFailed})>
      _loadRecommendedDrugs({
    required String plantType,
    required String finalLabel,
    required String searchName,
    required String rawLabel,
    String? diseaseCode,
  }) async {
    if (finalLabel.trim().isEmpty ||
        DrugRepository.isHealthyOrUndetectedLabel(finalLabel) ||
        DrugRepository.isUncertainDiagnosisLabel(finalLabel)) {
      return (drugs: const <Map<String, dynamic>>[], loadFailed: false);
    }

    try {
      final drugs = await _drugRepository.recommendDrugs(
        plantType: plantType,
        diseaseLabels: [rawLabel, searchName, finalLabel],
        diseaseCode: diseaseCode,
      );
      return (drugs: drugs, loadFailed: false);
    } catch (e) {
      AppLogger().warning('ScannerBloc', 'Error loading recommended drugs', e);
      return (drugs: const <Map<String, dynamic>>[], loadFailed: true);
    }
  }

  /// Pilih & jalankan model penyakit yang sesuai.
  /// Tomat memakai cloud URL (JSON); Padi & Teh memakai file lokal (multipart).
  Future<Map<String, dynamic>> _runDiseaseModel(
      String plantType, String imagePath, String cloudImageUrl) {
    switch (plantType) {
      case 'Padi':
        return _scannerService.predictRice(File(imagePath));
      case 'Teh':
        return _scannerService.predictTea(File(imagePath));
      case 'Tomat':
      default:
        return _scannerService.predictTomato(cloudImageUrl);
    }
  }

  // ─── Mapping label model -> nama_penyakit di Supabase ─────────────────────
  String _mapLabelToSearchName(String plantType, String label) {
    final normalized = label.trim().toLowerCase();

    // Healthy untuk semua tanaman
    if (DrugRepository.isHealthyLabel(label)) {
      return 'Sehat';
    }

    switch (plantType) {
      case 'Padi':
        return _padiMapping[normalized] ?? label;
      case 'Teh':
        return _tehMapping[normalized] ?? label;
      case 'Tomat':
      default:
        return _tomatoMapping[label] ??
            _tomatoMapping[label.toLowerCase()] ??
            label.replaceAll('Tomato_', '').replaceAll('_', ' ');
    }
  }

  // Tomat: label model PERSIS (case-sensitive) -> nama_penyakit
  static const Map<String, String> _tomatoMapping = {
    'Tomato_Bacterial_spot': 'Bacterial Spot (Bercak Bakteri)',
    'Tomato_Early_blight': 'Early Blight (Hawar Awal / Alternaria)',
    'Tomato_Late_blight': 'Late Blight (Hawar Lambat / Phytophthora)',
    'Tomato_Leaf_Mold': 'Leaf Mold (Jamur Daun)',
    'Tomato_Septoria_leaf_spot': 'Septoria Leaf Spot (Bercak Daun Septoria)',
    'Tomato_Spider_mites_Two_spotted_spider_mite':
        'Spider Mites (Tungau Laba-laba)',
    'Tomato_Target_Spot': 'Target Spot (Bercak Target)',
    'Tomato_Yellow_Leaf_Curl_Virus':
        'Tomato Yellow Leaf Curl Virus (Virus Kuning Keriting)',
    'Tomato_Mosaic_virus': 'Tomato Mosaic Virus (Virus Mosaik)',
  };

  // Padi: label model (lowercase) -> nama_penyakit
  static const Map<String, String> _padiMapping = {
    'brown spot': 'Brown Spot (Bercak Cokelat)',
    'leaf blast': 'Leaf Blast (Blas Daun)',
    'leaf scald': 'Leaf Scald (Gosong Daun / Hawar Pelepah Daun)',
    'narrow brown leaf spot': 'Narrow Brown Spot (Bercak Cokelat Sempit)',
    'narrow brown spot': 'Narrow Brown Spot (Bercak Cokelat Sempit)',
    'neck_blast': 'Neck Blast (Blas Leher / Patah Leher)',
    'neck blast': 'Neck Blast (Blas Leher / Patah Leher)',
    'rice hispa': 'Hispa (Hama Hispa Daun Padi)',
    'hispa': 'Hispa (Hama Hispa Daun Padi)',
    // 'bacterial leaf blight' & 'sheath blight' tidak punya detail di DB.
  };

  // Teh: label model (lowercase) -> nama_penyakit
  static const Map<String, String> _tehMapping = {
    'anthracnose': 'Anthracnose (Antraknosa)',
    'algal leaf': 'Algal Leaf Spot (Bercak Daun Alga)',
    'algal leaf spot': 'Algal Leaf Spot (Bercak Daun Alga)',
    'bird eye spot': 'Bird Eye Spot (Bercak Mata Burung)',
    'brown blight': 'Brown Blight (Hawar Cokelat)',
    'red leaf spot': 'Red Leaf Spot (Bercak Daun Merah)',
    // 'gray light' & 'white spot' tidak punya detail di DB.
  };

  void _onResetScanner(ResetScanner event, Emitter<ScannerState> emit) {
    emit(ScannerInitial(selectedPlantType: _currentPlantType));
  }
}
