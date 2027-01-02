import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:onnxruntime/onnxruntime.dart';
import 'package:agrinova/core/utils/security_validators.dart';

class LocalOnnxService {
  OrtSession? _session;

  // Sesuai dengan label di _tomatoMapping pada BLoC (PlantVillage dataset format)
  // Argmax index akan me-map langsung ke key label ini.
  final List<String> _labels = [
    'Tomato_Bacterial_spot',
    'Tomato_Early_blight',
    'Tomato_Late_blight',
    'Tomato_Leaf_Mold',
    'Tomato_Septoria_leaf_spot',
    'Tomato_Spider_mites_Two_spotted_spider_mite',
    'Tomato_Target_Spot',
    'Tomato_Yellow_Leaf_Curl_Virus',
    'Tomato_Mosaic_virus',
    'Tomato_healthy'
  ];

  Future<void> init() async {
    if (_session != null) return;

    OrtEnv.instance.init();

    // Gunakan OrtSessionOptions untuk load byte data
    final options = OrtSessionOptions();
    final rawAssetFile = await rootBundle.load('assets/models/tomato.onnx');
    final bytes = rawAssetFile.buffer.asUint8List();
    _session = OrtSession.fromBuffer(bytes, options);
  }

  void release() {
    _session?.release();
    _session = null;
    OrtEnv.instance.release();
  }

  /// Memproses gambar secara lokal tanpa koneksi internet menggunakan model ONNX
  /// Mengembalikan Map yang memiliki struktur persis seperti API Cloud:
  /// { 'label': 'Tomato_...', 'confidence': 0.0 - 1.0 }
  Future<Map<String, dynamic>> predictTomatoLocal(File imageFile) async {
    if (!await imageFile.exists()) {
      throw const FormatException('File gambar tidak ditemukan.');
    }
    final fileLength = await imageFile.length();
    SecurityValidators.validateImageFileSize(
      fileLength,
      maxBytes: SecurityValidators.defaultMaxImageBytes,
    );

    final imageBytes = await imageFile.readAsBytes();
    SecurityValidators.validateImageBytes(
      imageBytes,
      maxBytes: SecurityValidators.defaultMaxImageBytes,
      allowHeic: false,
    );

    await init();

    if (_session == null) {
      throw Exception('Gagal menginisialisasi model lokal');
    }

    img.Image? decodedImage = img.decodeImage(imageBytes);

    if (decodedImage == null) {
      throw Exception('Gagal memproses gambar');
    }

    // Resize ke ukuran yang disyaratkan oleh model (biasanya 224x224 untuk CNN image klasifikasi)
    final resized = img.copyResize(decodedImage, width: 224, height: 224);

    // Normalisasi gambar menjadi Float32 (1, 224, 224, 3) NHWC
    final Float32List inputData = Float32List(1 * 224 * 224 * 3);
    int index = 0;

    for (int y = 0; y < 224; y++) {
      for (int x = 0; x < 224; x++) {
        final pixel = resized.getPixel(x, y);

        // Asumsi format NHWC dan model butuh raw pixels [0..255] / atau norm [0..1]
        // Berdasarkan penelusuran model ini memakai scaling internal TF
        // atau standar raw float value karena tipe input Float32.
        inputData[index++] = pixel.r.toDouble();
        inputData[index++] = pixel.g.toDouble();
        inputData[index++] = pixel.b.toDouble();
      }
    }

    // Bentuk Tensor (Batch, Height, Width, Channels) - NHWC (karena convert TF to ONNX)
    final inputTensor = OrtValueTensor.createTensorWithDataList(
      inputData,
      [1, 224, 224, 3],
    );

    final runOptions = OrtRunOptions();

    // Nama input dibaca dari sesi (model tf2onnx ini memakai nama "input").
    final inputName = _session!.inputNames.first;

    final outputs = await _session!.runAsync(
      runOptions,
      {inputName: inputTensor},
    );

    final outputValue = outputs?.first?.value;
    if (outputValue == null || outputValue is! List) {
      throw Exception('Format output dari model ONNX tidak dikenali');
    }

    // outputValue berbentuk: [ [prob_class0, prob_class1, ... prob_class9] ]
    final probs = outputValue[0] as List;

    int maxIndex = 0;
    double maxProb = -1.0;

    for (int i = 0; i < probs.length; i++) {
      double prob =
          (probs[i] is double) ? probs[i] : (probs[i] as num).toDouble();
      if (prob > maxProb) {
        maxProb = prob;
        maxIndex = i;
      }
    }

    // Cleanups
    inputTensor.release();
    runOptions.release();
    if (outputs != null) {
      for (var element in outputs) {
        element?.release();
      }
    }

    return {
      'label': _labels[maxIndex],
      'confidence': maxProb,
    };
  }
}
