import 'dart:convert';
import 'dart:io';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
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
}
