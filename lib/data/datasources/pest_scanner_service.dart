import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:agrinova/core/constants/env_config.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/secure_http_client.dart';
import 'package:agrinova/core/utils/security_validators.dart';
import 'package:agrinova/data/repositories/drug_repository.dart';

/// Service yang membungkus seluruh model AI HuggingFace Space:
/// - MODEL_PLANT  : deteksi jenis tanaman (Padi/Teh/Tomat) - multipart file
/// - MODEL_TOMATO : penyakit tomat - JSON {image_url}
/// - MODEL_RICE   : penyakit padi - multipart file (/predict/cnn)
/// - MODEL_TEA    : penyakit teh  - multipart file
///
/// Seluruh output dinormalisasi ke {label, confidence} dengan confidence 0..1.
class PestScannerService {
  static const Duration defaultConnectTimeout = Duration(seconds: 20);
  static const Duration defaultRequestTimeout = Duration(seconds: 95);

  // HuggingFace Spaces need up to 90s to wake from sleep (cold start)
  static const Duration _hfTimeout = Duration(seconds: 90);
  static const Duration _hfResponseReadTimeout = Duration(seconds: 30);
  // Gemini Vision fast failover timeout (45s per model attempt)
  static const Duration _geminiTimeout = Duration(seconds: 45);

  final http.Client _httpClient;
  final bool _ownsClient;
  final Duration _hfRequestTimeout;
  final Duration _hfReadTimeout;
  final Duration _geminiRequestTimeout;
  final Duration _retryDelay;
  final String? _geminiApiKeyOverride;

  PestScannerService({
    http.Client? httpClient,
    Duration? hfTimeout,
    Duration? hfResponseReadTimeout,
    Duration? geminiTimeout,
    Duration? retryDelay,
    String? geminiApiKey,
  })  : _ownsClient = httpClient == null,
        _hfRequestTimeout = hfTimeout ?? _hfTimeout,
        _hfReadTimeout = hfResponseReadTimeout ?? _hfResponseReadTimeout,
        _geminiRequestTimeout = geminiTimeout ?? _geminiTimeout,
        _retryDelay = retryDelay ?? const Duration(milliseconds: 800),
        _geminiApiKeyOverride = geminiApiKey,
        _httpClient = httpClient ??
            SecureHttpClient(
              connectTimeout: defaultConnectTimeout,
              requestTimeout: defaultRequestTimeout,
            );

  // ─── Deteksi jenis tanaman (MODEL_PLANT) ──────────────────────────────────
  /// Mengembalikan {plant: 'Tomat'|'Padi'|'Teh', confidence: 0..1, accepted: bool}
  Future<Map<String, dynamic>> detectPlant(File image) async {
    final data = await _postMultipart(
      baseUrl: EnvConfig.modelPlantUrl,
      path: '/predict',
      image: image,
      tag: 'MODEL_PLANT',
    );

    return {
      'plant': (data['prediction'] ?? 'Tidak Diketahui').toString(),
      'confidence': _asDouble(data['confidence']), // sudah 0..1
      'accepted': data['accepted'] == true,
    };
  }

  // ─── Penyakit Tomat (MODEL_TOMATO) ────────────────────────────────────────
  /// Model tomat menerima image_url (JSON) dan mengembalikan confidence 0..100.
  Future<Map<String, dynamic>> predictTomato(String imageUrl) async {
    try {
      final Uri url = Uri.parse('${EnvConfig.modelTomatoUrl}/predict');
      AppLogger().debug('PestScannerService', 'MODEL_TOMATO: POST to $url');

      final response = await _httpClient
          .post(
            url,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'image_url': imageUrl}),
          )
          .timeout(_hfRequestTimeout);

      AppLogger().debug(
        'PestScannerService',
        'MODEL_TOMATO: status ${response.statusCode}',
      );

      if (response.statusCode == 200) {
        final data = _decodeJsonMap(response.body, tag: 'MODEL_TOMATO');
        return {
          'label': (data['label'] ?? 'Tidak Diketahui').toString(),
          'confidence': _asDouble(data['confidence']) / 100.0,
        };
      }
      throw _handleError(response);
    } on TimeoutException {
      throw Exception('Koneksi timeout. Server mungkin sedang inisialisasi, coba lagi.');
    } on SocketException {
      throw Exception('Masalah koneksi internet. Silakan periksa jaringan Anda.');
    } on http.ClientException catch (e) {
      AppLogger().warning('PestScannerService', 'MODEL_TOMATO HTTP client error', e);
      throw Exception('Gagal terhubung ke server AI. Periksa koneksi internet Anda.');
    } catch (e) {
      AppLogger().warning('PestScannerService', 'MODEL_TOMATO Exception', e);
      rethrow;
    }
  }

  // ─── Penyakit Padi (MODEL_RICE) ───────────────────────────────────────────
  /// Endpoint /predict/cnn, multipart file, confidence sudah 0..1.
  Future<Map<String, dynamic>> predictRice(File image) async {
    final data = await _postMultipart(
      baseUrl: EnvConfig.modelRiceUrl,
      path: '/predict/cnn',
      image: image,
      tag: 'MODEL_RICE',
    );

    return {
      'label': (data['predicted_class'] ?? 'Tidak Diketahui').toString(),
      'confidence': _asDouble(data['confidence']), // sudah 0..1
    };
  }

  // ─── Penyakit Teh (MODEL_TEA) ─────────────────────────────────────────────
  /// Endpoint /predict, multipart file, confidence 0..100.
  Future<Map<String, dynamic>> predictTea(File image) async {
    final data = await _postMultipart(
      baseUrl: EnvConfig.modelTeaUrl,
      path: '/predict',
      image: image,
      tag: 'MODEL_TEA',
    );

    return {
      'label': (data['prediction'] ?? 'Tidak Diketahui').toString(),
      'confidence': _asDouble(data['confidence']) / 100.0,
    };
  }

  // ─── Helper multipart bersama ─────────────────────────────────────────────
  Future<Map<String, dynamic>> _postMultipart({
    required String baseUrl,
    required String path,
    required File image,
    required String tag,
  }) async {
    try {
      final fileLength = await image.length();
      SecurityValidators.validateImageFileSize(
        fileLength,
        maxBytes: SecurityValidators.defaultMaxImageBytes,
      );
      final bytes = await image.readAsBytes();
      final verifiedMime = SecurityValidators.validateImageBytes(
        bytes,
        maxBytes: SecurityValidators.defaultMaxImageBytes,
        allowHeic: false,
      );
      final ext = verifiedMime == 'image/png'
          ? 'png'
          : (verifiedMime == 'image/webp' ? 'webp' : 'jpg');

      final Uri url = Uri.parse('$baseUrl$path');
      AppLogger().debug('PestScannerService', '$tag: POST (multipart) to $url');

      final request = http.MultipartRequest('POST', url)
        ..files.add(http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: 'plant_scan.$ext',
        ));

      final streamed = await _httpClient.send(request).timeout(_hfRequestTimeout);
      final response =
          await http.Response.fromStream(streamed).timeout(_hfReadTimeout);

      AppLogger().debug(
        'PestScannerService',
        '$tag: status ${response.statusCode}',
      );

      if (response.statusCode == 200) {
        return _decodeJsonMap(response.body, tag: tag);
      }
      throw _handleError(response);
    } on FormatException {
      rethrow;
    } on TimeoutException {
      throw Exception('Koneksi timeout. Server mungkin sedang inisialisasi, coba lagi.');
    } on SocketException {
      throw Exception('Masalah koneksi internet. Silakan periksa jaringan Anda.');
    } on http.ClientException catch (e) {
      AppLogger().warning('PestScannerService', '$tag HTTP client error', e);
      throw Exception('Gagal terhubung ke server AI. Periksa koneksi internet Anda.');
    } catch (e) {
      AppLogger().warning('PestScannerService', '$tag Exception', e);
      rethrow;
    }
  }

  // ─── Deteksi & Analisis Penyakit Daun menggunakan Gemini Vision AI ────────
  /// Prompt Gemini Vision dengan field opsional `disease_code` dari daftar tertutup canonicalId per tanaman.
  static String buildGeminiVisionPrompt() {
    final codesByCrop = DrugRepository.supportedDiseaseCodesByCrop;
    final tomatCodes = (codesByCrop['tomat'] ?? const []).join(', ');
    final padiCodes = (codesByCrop['padi'] ?? const []).join(', ');
    final tehCodes = (codesByCrop['teh'] ?? const []).join(', ');

    return '''
Kamu adalah pakar kecerdasan buatan khusus pertanian (Plant Pathology & Crop Expert).
Tugasmu adalah menganalisis foto yang diunggah pengguna.

Lakukan dua langkah validasi:
1. PERIKSA APAKAH GAMBAR INI MERUPAKAN TANAMAN, DAUN, ATAU HASIL PERTANIAN/PERKEBUNAN.
   - Jika gambar BUKAN tanaman/daun (misalnya foto selfie manusia, mobil/motor, gedung, hewan peliharaan, sepatu, pakaian, dokumen, peralatan rumah tangga, dll.), set `is_plant` menjadi `false` dan berikan alasan singkat.
2. JIKA INI MERUPAKAN TANAMAN/DAUN:
   - Set `is_plant` menjadi `true`.
   - Identifikasi jenis tanaman. Jika tanamannya adalah tomat, padi, atau teh, field `plant_type` WAJIB diisi persis `Tomat`, `Padi`, atau `Teh` (tanpa kata "Tanaman"/"Daun", tanpa bahasa Inggris, dan tanpa nama ilmiah dalam tanda kurung). Untuk tanaman lain, tulis nama tanamannya (misalnya: Cabai, Jagung, Bawang, dll.).
   - Diagnosa apakah tanaman Sehat atau Terserang Penyakit/Hama. Berikan nama penyakit/hama secara spesifik (beserta nama lokal/Indonesia yang umum).
   - Isi field opsional `disease_code` HANYA dengan salah satu kode kanonik yang cocok dengan jenis tanamannya dari daftar tertutup berikut (set `null` jika tanaman sehat, tanaman lain, atau tidak yakin):
     - Tomat: $tomatCodes
     - Padi: $padiCodes
     - Teh: $tehCodes
   - Berikan nilai kepastian (confidence: 0.0 sampai 1.0).
   - Berikan deskripsi singkat gejala, rekomendasi tindakan penanganan, dan langkah pencegahan.

BERIKAN KELUARAN HANYA DALAM FORMAT JSON BERSIH (Strict JSON format tanpa markdown backticks atau teks lain):
{
  "is_plant": true,
  "reason": "Alasan jika bukan tanaman",
  "plant_type": "Nama Tanaman",
  "disease_name": "Nama Penyakit atau Sehat",
  "disease_code": null,
  "confidence": 0.95,
  "description": "Penjelasan singkat gejala",
  "recommendation": "Tindakan penanganan dan obat/pupuk yang disarankan",
  "prevention": "Langkah pencegahan"
}
''';
  }

  /// Mengisikan {is_plant, reason, plant_type, disease_name, disease_code, confidence, description, recommendation, prevention}
  Future<Map<String, dynamic>> analyzeWithGeminiVision(File imageFile) async {
    final apiKey = _geminiApiKeyOverride ?? EnvConfig.geminiApiKey;
    if (apiKey.isEmpty) {
      throw Exception('Layanan AI belum dikonfigurasi pada aplikasi.');
    }

    final fileLength = await imageFile.length();
    SecurityValidators.validateImageFileSize(
      fileLength,
      maxBytes: SecurityValidators.defaultMaxImageBytes,
    );
    final bytes = await imageFile.readAsBytes();
    final mimeType = SecurityValidators.validateImageBytes(
      bytes,
      maxBytes: SecurityValidators.defaultMaxImageBytes,
      allowHeic: true,
    );
    final base64Image = base64Encode(bytes);

    const candidateModels = [
      'gemini-3.6-flash',
      'gemini-3.5-flash',
      'gemini-3.5-flash-lite',
      'gemini-3.8-flash',
    ];

    final promptText = buildGeminiVisionPrompt();

    final bodyPayload = jsonEncode({
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': promptText},
            {
              'inline_data': {
                'mime_type': mimeType,
                'data': base64Image,
              }
            }
          ]
        }
      ]
    });

    var hadTimeout = false;
    var hadNetworkError = false;
    var hadQuotaError = false;
    var hadFailure = false;

    for (final model in candidateModels) {
      final Uri url = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
      );

      try {
        AppLogger().debug('PestScannerService', 'GeminiVision: POST to $url');

        final response = await _httpClient
            .post(
              url,
              headers: {
                'Content-Type': 'application/json',
                'x-goog-api-key': apiKey,
              },
              body: bodyPayload,
            )
            .timeout(_geminiRequestTimeout);

        if (response.statusCode == 200) {
          final resData = jsonDecode(response.body) as Map<String, dynamic>;
          final candidates = resData['candidates'] as List?;
          if (candidates != null && candidates.isNotEmpty) {
            final parts = candidates[0]['content']?['parts'] as List?;
            if (parts != null && parts.isNotEmpty) {
              String rawText = (parts[0]['text'] ?? '').toString().trim();
              if (rawText.startsWith('```json')) {
                rawText = rawText.substring(7);
              } else if (rawText.startsWith('```')) {
                rawText = rawText.substring(3);
              }
              if (rawText.endsWith('```')) {
                rawText = rawText.substring(0, rawText.length - 3);
              }
              rawText = rawText.trim();

              final parsedJson = jsonDecode(rawText) as Map<String, dynamic>;
              return parsedJson;
            }
          }
        } else {
          hadFailure = true;
          if (response.statusCode == 429) {
            hadQuotaError = true;
          }
          AppLogger().warning(
            'PestScannerService',
            'GeminiVision: Model $model status ${response.statusCode}, trying next model...',
          );
          if (_retryDelay > Duration.zero) {
            await Future.delayed(_retryDelay);
          }
        }
      } on TimeoutException catch (e) {
        hadTimeout = true;
        hadFailure = true;
        AppLogger().warning(
          'PestScannerService',
          'GeminiVision: Timeout on model $model',
          e,
        );
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      } on SocketException catch (e) {
        hadNetworkError = true;
        hadFailure = true;
        AppLogger().warning(
          'PestScannerService',
          'GeminiVision: Network error on model $model',
          e,
        );
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      } on http.ClientException catch (e) {
        hadNetworkError = true;
        hadFailure = true;
        AppLogger().warning(
          'PestScannerService',
          'GeminiVision: HTTP client error on model $model',
          e,
        );
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      } catch (e) {
        hadFailure = true;
        AppLogger().warning(
          'PestScannerService',
          'GeminiVision: Exception on model $model',
          e,
        );
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      }
    }

    if (hadTimeout) {
      throw TimeoutException(
        'Analisis gambar melebihi batas waktu. Silakan coba lagi.',
      );
    }
    if (hadNetworkError) {
      throw Exception(
        'Tidak ada koneksi internet. Periksa jaringan Anda lalu coba lagi.',
      );
    }
    if (hadQuotaError) {
      throw Exception(
        'Terlalu banyak permintaan ke server AI (429). Silakan coba beberapa saat lagi.',
      );
    }
    throw Exception(
      hadFailure
          ? 'Gagal melakukan analisis Gemini Vision. Server sedang sibuk, silakan coba lagi.'
          : 'Tidak ada hasil analisis dari server AI.',
    );
  }

  void dispose() {
    if (_ownsClient) {
      _httpClient.close();
    }
  }

  Map<String, dynamic> _decodeJsonMap(String body, {required String tag}) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
      AppLogger().warning(
        'PestScannerService',
        '$tag returned non-object JSON payload',
      );
      throw Exception(
        'Respons dari server AI tidak valid. Silakan coba lagi nanti.',
      );
    } on FormatException catch (e) {
      AppLogger().warning('PestScannerService', '$tag invalid JSON response', e);
      throw Exception(
        'Respons dari server AI tidak valid. Silakan coba lagi nanti.',
      );
    }
  }

  double _asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0.0;
  }

  Exception _handleError(http.Response response) {
    AppLogger().warning(
      'PestScannerService',
      'Model API error status ${response.statusCode}',
    );

    switch (response.statusCode) {
      case 404:
        return Exception(
            'Endpoint model tidak ditemukan (404). Silakan coba lagi nanti.');
      case 429:
        return Exception(
            'Terlalu banyak permintaan ke server AI (429). Silakan coba lagi nanti.');
      case 500:
        return Exception(
            'Server model mengalami gangguan (500). Silakan coba lagi nanti.');
      case 503:
        return Exception(
            'Model sedang dalam proses inisialisasi atau sedang sibuk (503).');
      default:
        return Exception(
            'Gagal menghubungi model AI (Status: ${response.statusCode}).');
    }
  }
}
