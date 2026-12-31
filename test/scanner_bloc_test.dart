import 'package:flutter_test/flutter_test.dart';
import 'package:agrinova/features/scanner/bloc/scanner_bloc.dart';
import 'package:agrinova/features/scanner/bloc/scanner_event.dart';
import 'package:agrinova/features/scanner/bloc/scanner_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ScannerBloc Tests', () {
    late ScannerBloc scannerBloc;

    setUp(() {
      scannerBloc = ScannerBloc();
    });

    tearDown(() {
      scannerBloc.close();
    });

    test('Initial state is ScannerInitial with default plant Tomat', () {
      expect(scannerBloc.state, const ScannerInitial(selectedPlantType: 'Tomat'));
    });

    test('SetPlantType updates selected plant type when supported', () async {
      final states = <ScannerState>[];
      final subscription = scannerBloc.stream.listen(states.add);

      scannerBloc.add(SetPlantType('Padi'));
      await pumpEventQueue();

      expect(states.length, 1);
      expect(states.first, const ScannerInitial(selectedPlantType: 'Padi'));

      await subscription.cancel();
    });

    test('SetPlantType ignores unsupported plant type', () async {
      final states = <ScannerState>[];
      final subscription = scannerBloc.stream.listen(states.add);

      scannerBloc.add(SetPlantType('Mangga'));
      await pumpEventQueue();

      expect(states.isEmpty, true);

      await subscription.cancel();
    });

    test('ResetScanner resets state to ScannerInitial', () async {
      final states = <ScannerState>[];
      final subscription = scannerBloc.stream.listen(states.add);

      scannerBloc.add(SetPlantType('Teh'));
      scannerBloc.add(ResetScanner());
      await pumpEventQueue();

      expect(states.last, const ScannerInitial(selectedPlantType: 'Teh'));

      await subscription.cancel();
    });

    test('getRecommendedDrugsForTesting uses DrugRepository and preserves organik and peringatan', () async {
      final recommended = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Tomat',
        finalLabel: 'Late Blight (Hawar Lambat / Phytophthora)',
        searchName: 'Late Blight (Hawar Lambat / Phytophthora)',
        rawLabel: 'Tomato_Late_blight',
      );

      expect(recommended, isNotEmpty);
      final organicMatch = recommended.firstWhere((d) => d['id'] == 'ORG-002');
      expect(organicMatch['organik'], isTrue);
      expect((organicMatch['peringatan'] as String).trim(), isNotEmpty);
    });

    test('getRecommendedDrugsForTesting returns empty list for unknown disease labels', () async {
      final recommended = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Tomat',
        finalLabel: 'Penyakit Tidak Dikenal',
        searchName: 'Penyakit Tidak Dikenal',
        rawLabel: 'Unknown_Disease',
      );

      expect(recommended, isEmpty);
    });

    test('getRecommendedDrugsForTesting prioritizes valid diseaseCode and rejects crop mismatch', () async {
      final matched = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Tomat',
        finalLabel: 'Busuk Daun (Phytophthora infestans)',
        searchName: 'Busuk Daun (Phytophthora infestans)',
        rawLabel: 'Busuk Daun (Phytophthora infestans)',
        diseaseCode: 'tomato_late_blight',
      );
      expect(matched.map((d) => d['id']), contains('ORG-002'));

      final mismatched = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Padi',
        finalLabel: 'Penyakit Tidak Dikenal',
        searchName: 'Penyakit Tidak Dikenal',
        rawLabel: 'Penyakit Tidak Dikenal',
        diseaseCode: 'tomato_late_blight',
      );
      expect(mismatched, isEmpty);

      final healthyOverridesCode = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Tomat',
        finalLabel: 'Tanaman Sehat',
        searchName: 'Tanaman Sehat',
        rawLabel: 'Tanaman Sehat',
        diseaseCode: 'tomato_late_blight',
      );
      expect(healthyOverridesCode, isEmpty);

      final conflictingCode = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Tomat',
        finalLabel: 'Bercak Bakteri',
        searchName: 'Bercak Bakteri',
        rawLabel: 'Bercak Bakteri',
        diseaseCode: 'tomato_late_blight',
      );
      expect(conflictingCode, isEmpty);

      final uncertainDrugs = await scannerBloc.getRecommendedDrugsForTesting(
        plantType: 'Tomat',
        finalLabel: 'Diagnosis Belum Pasti',
        searchName: 'Diagnosis Belum Pasti',
        rawLabel: 'Busuk Daun',
        diseaseCode: 'tomato_bacterial_spot',
      );
      expect(uncertainDrugs, isEmpty);
    });

    test('buildAutoDetectPestData returns inconsistent-detection guidance without Gemini recommendation or Supabase data for Diagnosis Belum Pasti',
        () {
      final pestData = ScannerBloc.buildAutoDetectPestData(
        resolvedDiseaseName: 'Diagnosis Belum Pasti',
        rawDiseaseName: 'Busuk Daun',
        geminiResult: const {
          'description': 'Deskripsi Gemini yang tidak boleh dipakai',
          'recommendation': 'Semprot fungisida mankozeb segera',
          'prevention': 'Pencegahan Gemini',
        },
        supabasePestData: const {
          'nama_penyakit': 'Busuk Daun',
          'deskripsi_penyakit': 'Data Supabase yang tidak boleh dipakai',
          'penanganan': 'Gunakan fungisida dari Supabase',
          'obat': 'Obat Supabase',
        },
      );

      expect(pestData, isNotNull);
      expect(pestData!['nama_penyakit'], equals('Diagnosis Belum Pasti'));
      expect(pestData['deskripsi_penyakit'], contains('tidak konsisten'));
      expect(pestData['penanganan'], contains('foto ulang'));
      expect(pestData['penanganan'], contains('PPL'));
      expect(pestData['obat'], isNull);

      final combinedText = pestData.values.join(' ').toLowerCase();
      expect(combinedText, isNot(contains('mankozeb')));
      expect(combinedText, isNot(contains('fungisida')));
      expect(combinedText, isNot(contains('supabase')));
      expect(combinedText, isNot(contains('gemini')));
    });
  });
}
