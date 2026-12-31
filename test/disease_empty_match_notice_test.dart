import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:agrinova/data/models/prediction_history.dart';
import 'package:agrinova/data/repositories/drug_repository.dart';
import 'package:agrinova/features/history/screens/history_detail_screen.dart';
import 'package:agrinova/features/scanner/bloc/scanner_bloc.dart';
import 'package:agrinova/features/scanner/bloc/scanner_state.dart';
import 'package:agrinova/features/scanner/screens/scanner_screen.dart';
import 'package:agrinova/widgets/no_drug_match_notice.dart';

class _InMemoryAssetLoader extends AssetLoader {
  final Map<String, dynamic> translations;
  const _InMemoryAssetLoader(this.translations);

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async {
    return translations;
  }
}

class _SeededScannerBloc extends ScannerBloc {
  _SeededScannerBloc(ScannerState initialState) {
    // ignore: invalid_use_of_visible_for_testing_member
    emit(initialState);
  }
}

class _FailingAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    throw StateError('Simulated catalog load failure');
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    throw StateError('Simulated catalog load failure');
  }
}

class _PendingDrugRepository extends DrugRepository {
  final Completer<List<Map<String, dynamic>>> completer;
  _PendingDrugRepository(this.completer);

  @override
  Future<List<Map<String, dynamic>>> recommendDrugs({
    required String plantType,
    required List<String> diseaseLabels,
    String? diseaseCode,
  }) =>
      completer.future;
}

late Map<String, dynamic> _idTranslations;

Widget _wrapWithLocalization(Widget child) {
  return EasyLocalization(
    supportedLocales: const [Locale('id'), Locale('en')],
    path: 'assets/translations',
    fallbackLocale: const Locale('id'),
    startLocale: const Locale('id'),
    assetLoader: _InMemoryAssetLoader(_idTranslations),
    child: Builder(
      builder: (context) => MaterialApp(
        theme: ThemeData(useMaterial3: true),
        localizationsDelegates: context.localizationDelegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        home: child,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await EasyLocalization.ensureInitialized();
    final jsonStr =
        File('assets/translations/id.json').readAsStringSync();
    _idTranslations = jsonDecode(jsonStr) as Map<String, dynamic>;
  });

  group('ScannerView empty-match and viral notices', () {
    testWidgets(
        'shows PPL empty-match notice and preserves Supabase obat when no catalog drug matches',
        (tester) async {
      final bloc = _SeededScannerBloc(
        const ScannerSuccess(
          imagePath: '/tmp/nonexistent.jpg',
          cloudImageUrl: '',
          label: 'Hispa (Hama Hispa Daun Padi)',
          confidence: 0.91,
          plantType: 'Padi',
          pestData: {
            'nama_penyakit': 'Hispa (Hama Hispa Daun Padi)',
            'obat': 'Saran khusus dari database Supabase untuk hispa.',
          },
          recommendedDrugs: [],
        ),
      );
      addTearDown(bloc.close);

      await tester.pumpWidget(
        _wrapWithLocalization(
          BlocProvider<ScannerBloc>.value(
            value: bloc,
            child: const ScannerView(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('no_matching_drug_notice')), findsOneWidget);
      expect(find.byKey(const Key('viral_disease_notice')), findsNothing);
      expect(find.textContaining('PPL'), findsOneWidget);
      // Preserves Supabase disease['obat']
      expect(
        find.text('Saran khusus dari database Supabase untuk hispa.'),
        findsOneWidget,
      );
    });

    testWidgets(
        'shows viral notice explaining pesticides do not cure viruses and vector control',
        (tester) async {
      final bloc = _SeededScannerBloc(
        const ScannerSuccess(
          imagePath: '/tmp/nonexistent.jpg',
          cloudImageUrl: '',
          label: 'Tomato Yellow Leaf Curl Virus (Virus Kuning Keriting)',
          confidence: 0.95,
          plantType: 'Tomat',
          pestData: {
            'nama_penyakit':
                'Tomato Yellow Leaf Curl Virus (Virus Kuning Keriting)',
            'obat': 'Cabut tanaman terserang dan kendalikan kutu kebul.',
          },
          recommendedDrugs: [],
        ),
      );
      addTearDown(bloc.close);

      await tester.pumpWidget(
        _wrapWithLocalization(
          BlocProvider<ScannerBloc>.value(
            value: bloc,
            child: const ScannerView(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('viral_disease_notice')), findsOneWidget);
      expect(find.byKey(const Key('no_matching_drug_notice')), findsNothing);
      expect(find.textContaining('virus'), findsWidgets);
      expect(find.textContaining('vektor'), findsOneWidget);
      // Preserves Supabase disease['obat']
      expect(
        find.text('Cabut tanaman terserang dan kendalikan kutu kebul.'),
        findsOneWidget,
      );
    });
  });

  group('HistoryDetailScreen empty-match and viral notices', () {
    testWidgets('shows PPL empty-match notice for unmatched disease in history',
        (tester) async {
      final historyItem = PredictionHistory(
        id: 'h-1',
        userId: 'u-1',
        imageUrl: '',
        plantType: 'Padi',
        disease: 'Hispa (Hama Hispa Daun Padi)',
        confidence: 0.88,
        severity: 'Sedang',
        status: 'Success',
        createdAt: DateTime(2026, 6, 1),
      );

      final repo = DrugRepository();
      await tester.runAsync(() => repo.fetchDrugs());

      await tester.pumpWidget(
        _wrapWithLocalization(
          HistoryDetailScreen(
            item: historyItem,
            drugRepository: repo,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('no_matching_drug_notice')), findsOneWidget);
      expect(find.byKey(const Key('viral_disease_notice')), findsNothing);
      expect(find.textContaining('PPL'), findsOneWidget);
    });

    testWidgets('shows viral notice for viral disease in history',
        (tester) async {
      final historyItem = PredictionHistory(
        id: 'h-2',
        userId: 'u-1',
        imageUrl: '',
        plantType: 'Tomat',
        disease: 'Tomato Yellow Leaf Curl Virus (Virus Kuning Keriting)',
        confidence: 0.94,
        severity: 'Tinggi',
        status: 'Success',
        createdAt: DateTime(2026, 6, 1),
      );

      await tester.pumpWidget(
        _wrapWithLocalization(
          HistoryDetailScreen(
            item: historyItem,
            drugRepository: DrugRepository(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('viral_disease_notice')), findsOneWidget);
      expect(find.byKey(const Key('no_matching_drug_notice')), findsNothing);
      expect(find.textContaining('vektor'), findsOneWidget);
    });
  });

  group('NoDrugMatchNotice.shouldShow suppression rules', () {
    test('returns false for healthy, failed detection, empty, loading, and catalog error',
        () {
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Sehat',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Healthy',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Tidak Diketahui',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'tidak diketahui',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Tidak Terdeteksi',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'tidak terdeteksi',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: '',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: '   ',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Hispa (Hama Hispa Daun Padi)',
          recommendedDrugs: const [],
          isLoading: true,
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Hispa (Hama Hispa Daun Padi)',
          recommendedDrugs: const [],
          catalogLoadFailed: true,
        ),
        isFalse,
      );
      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Hispa (Hama Hispa Daun Padi)',
          recommendedDrugs: const [],
        ),
        isTrue,
      );
    });

    testWidgets(
        'ScannerView hides empty drug notice when healthy, detection failed, loading, or catalog load failed',
        (tester) async {
      // 1. Loading state
      final loadingBloc = _SeededScannerBloc(
        const ScannerLoading(message: 'Menganalisis...'),
      );
      addTearDown(loadingBloc.close);

      await tester.pumpWidget(
        _wrapWithLocalization(
          BlocProvider<ScannerBloc>.value(
            value: loadingBloc,
            child: const ScannerView(),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(NoDrugMatchNotice), findsNothing);

      // 2. Healthy, Tidak Diketahui, Tidak Terdeteksi, empty string
      for (final label in [
        'Sehat',
        'Tidak Diketahui',
        'tidak diketahui',
        'Tidak Terdeteksi',
        'tidak terdeteksi',
        '',
      ]) {
        final bloc = _SeededScannerBloc(
          ScannerSuccess(
            imagePath: '/tmp/nonexistent.jpg',
            cloudImageUrl: '',
            label: label,
            confidence: 0.9,
            plantType: 'Tomat',
            recommendedDrugs: const [],
          ),
        );
        addTearDown(bloc.close);

        await tester.pumpWidget(
          _wrapWithLocalization(
            BlocProvider<ScannerBloc>.value(
              value: bloc,
              child: const ScannerView(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byType(NoDrugMatchNotice),
          findsNothing,
          reason: 'ScannerView must hide notice for label "$label"',
        );
      }

      // 3. Catalog load error
      final failedBloc = _SeededScannerBloc(
        const ScannerSuccess(
          imagePath: '/tmp/nonexistent.jpg',
          cloudImageUrl: '',
          label: 'Hispa (Hama Hispa Daun Padi)',
          confidence: 0.91,
          plantType: 'Padi',
          recommendedDrugs: [],
          drugCatalogLoadFailed: true,
        ),
      );
      addTearDown(failedBloc.close);

      await tester.pumpWidget(
        _wrapWithLocalization(
          BlocProvider<ScannerBloc>.value(
            value: failedBloc,
            child: const ScannerView(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(NoDrugMatchNotice), findsNothing);
    });

    testWidgets(
        'HistoryDetailScreen hides empty drug notice when loading, healthy, detection failed, or catalog load failed',
        (tester) async {
      // 1. Loading state
      final completer = Completer<List<Map<String, dynamic>>>();
      final pendingRepo = _PendingDrugRepository(completer);
      await tester.pumpWidget(
        _wrapWithLocalization(
          HistoryDetailScreen(
            item: PredictionHistory(
              id: 'h-loading',
              userId: 'u-1',
              imageUrl: '',
              plantType: 'Padi',
              disease: 'Hispa (Hama Hispa Daun Padi)',
              confidence: 0.85,
              severity: 'Sedang',
              status: 'Success',
              createdAt: DateTime(2026, 6, 1),
            ),
            drugRepository: pendingRepo,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(NoDrugMatchNotice), findsNothing);
      completer.complete(const []);
      await tester.pump();

      // 2. Healthy, Tidak Diketahui, Tidak Terdeteksi, empty
      for (final label in [
        'Sehat',
        'Tidak Diketahui',
        'Tidak Terdeteksi',
        '',
      ]) {
        await tester.pumpWidget(
          _wrapWithLocalization(
            HistoryDetailScreen(
              key: ValueKey('history_$label'),
              item: PredictionHistory(
                id: 'h-$label',
                userId: 'u-1',
                imageUrl: '',
                plantType: 'Tomat',
                disease: label,
                confidence: 0.85,
                severity: 'Rendah',
                status: 'Success',
                createdAt: DateTime(2026, 6, 1),
              ),
              drugRepository: DrugRepository(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          find.byType(NoDrugMatchNotice),
          findsNothing,
          reason: 'HistoryDetailScreen must hide notice for label "$label"',
        );
      }

      // 3. Catalog load error
      final failingRepo = DrugRepository(assetBundle: _FailingAssetBundle());
      await tester.pumpWidget(
        _wrapWithLocalization(
          HistoryDetailScreen(
            key: const ValueKey('history_catalog_error'),
            item: PredictionHistory(
              id: 'h-error',
              userId: 'u-1',
              imageUrl: '',
              plantType: 'Padi',
              disease: 'Hispa (Hama Hispa Daun Padi)',
              confidence: 0.88,
              severity: 'Sedang',
              status: 'Success',
              createdAt: DateTime(2026, 6, 1),
            ),
            drugRepository: failingRepo,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(NoDrugMatchNotice), findsNothing);
    });

    test('NoDrugMatchNotice.shouldShow treats negative healthy forms and Diagnosis Belum Pasti as non-healthy',
        () {
      const negativeForms = [
        'tidak sehat',
        'Tidak Sehat',
        'kurang sehat',
        'belum sehat',
        'bukan sehat',
        'not healthy',
        'unhealthy',
      ];
      for (final label in negativeForms) {
        expect(
          NoDrugMatchNotice.shouldShow(
            diseaseLabel: label,
            recommendedDrugs: const [],
          ),
          isTrue,
          reason: 'Notice must be shown for non-healthy label "$label"',
        );
      }

      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: DrugRepository.uncertainDiagnosisLabel,
          recommendedDrugs: const [],
        ),
        isTrue,
      );

      expect(
        NoDrugMatchNotice.shouldShow(
          diseaseLabel: 'Tanaman Sehat',
          recommendedDrugs: const [],
        ),
        isFalse,
      );
    });

    testWidgets(
        'ScannerView and HistoryDetailScreen show uncertain-diagnosis notice (not missing-from-catalog) for Diagnosis Belum Pasti',
        (tester) async {
      // Verify both id.json and en.json define localized uncertain-diagnosis strings
      final enJson = jsonDecode(
        File('assets/translations/en.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(
        (_idTranslations['scanner'] as Map<String, dynamic>)['uncertain_diagnosis_title'],
        isNotEmpty,
      );
      expect(
        (_idTranslations['scanner'] as Map<String, dynamic>)['uncertain_diagnosis_body'],
        isNotEmpty,
      );
      expect(
        (enJson['scanner'] as Map<String, dynamic>)['uncertain_diagnosis_title'],
        isNotEmpty,
      );
      expect(
        (enJson['scanner'] as Map<String, dynamic>)['uncertain_diagnosis_body'],
        isNotEmpty,
      );

      // 1. ScannerView
      final bloc = _SeededScannerBloc(
        ScannerSuccess(
          imagePath: '/tmp/nonexistent.jpg',
          cloudImageUrl: '',
          label: DrugRepository.uncertainDiagnosisLabel,
          confidence: 0.82,
          plantType: 'Tomat',
          pestData: DrugRepository.buildUncertainDiagnosisPestData(),
          recommendedDrugs: const [],
        ),
      );
      addTearDown(bloc.close);

      await tester.pumpWidget(
        _wrapWithLocalization(
          BlocProvider<ScannerBloc>.value(
            value: bloc,
            child: const ScannerView(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('uncertain_diagnosis_notice')), findsOneWidget);
      expect(find.byKey(const Key('no_matching_drug_notice')), findsNothing);
      expect(find.byKey(const Key('viral_disease_notice')), findsNothing);
      expect(find.textContaining('Belum Ada Obat yang Cocok'), findsNothing);
      expect(find.textContaining('tidak konsisten'), findsWidgets);

      // 2. HistoryDetailScreen
      await tester.pumpWidget(
        _wrapWithLocalization(
          HistoryDetailScreen(
            key: const ValueKey('history_uncertain'),
            item: PredictionHistory(
              id: 'h-uncertain',
              userId: 'u-1',
              imageUrl: '',
              plantType: 'Tomat',
              disease: DrugRepository.uncertainDiagnosisLabel,
              confidence: 0.82,
              severity: 'Pending',
              status: 'Success',
              createdAt: DateTime(2026, 6, 1),
            ),
            drugRepository: DrugRepository(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('uncertain_diagnosis_notice')), findsOneWidget);
      expect(find.byKey(const Key('no_matching_drug_notice')), findsNothing);
      expect(find.byKey(const Key('viral_disease_notice')), findsNothing);
      expect(find.textContaining('Belum Ada Obat yang Cocok'), findsNothing);
      expect(find.text('Rekomendasi Produk Obat'), findsNothing);
    });

    testWidgets(
        'HistoryDetailScreen treats negative healthy forms as NOT healthy and Tanaman Sehat as healthy',
        (tester) async {
      await tester.pumpWidget(
        _wrapWithLocalization(
          HistoryDetailScreen(
            key: const ValueKey('history_tidak_sehat'),
            item: PredictionHistory(
              id: 'h-tidak-sehat',
              userId: 'u-1',
              imageUrl: '',
              plantType: 'Tomat',
              disease: 'Tidak Sehat',
              confidence: 0.80,
              severity: 'Pending',
              status: 'Success',
              createdAt: DateTime(2026, 6, 1),
            ),
            drugRepository: DrugRepository(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byIcon(Icons.warning_amber_outlined), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_outline), findsNothing);
      expect(find.byKey(const Key('no_matching_drug_notice')), findsOneWidget);

      await tester.pumpWidget(
        _wrapWithLocalization(
          HistoryDetailScreen(
            key: const ValueKey('history_tanaman_sehat'),
            item: PredictionHistory(
              id: 'h-tanaman-sehat',
              userId: 'u-1',
              imageUrl: '',
              plantType: 'Tomat',
              disease: 'Tanaman Sehat',
              confidence: 0.95,
              severity: 'Rendah',
              status: 'Success',
              createdAt: DateTime(2026, 6, 1),
            ),
            drugRepository: DrugRepository(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
      expect(find.byIcon(Icons.warning_amber_outlined), findsNothing);
      expect(find.byType(NoDrugMatchNotice), findsNothing);
    });
  });
}
