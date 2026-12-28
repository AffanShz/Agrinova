import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agrinova/features/drugs/screens/drug_detail_screen.dart';

Future<List<Map<String, dynamic>>> _loadRawCatalog() async {
  final jsonString = await rootBundle.loadString('katalog_obat_tanaman.json');
  final data = jsonDecode(jsonString) as List<dynamic>;
  return data.map((e) => Map<String, dynamic>.from(e as Map)).toList();
}

Future<void> _pumpDetailScreen(
  WidgetTester tester,
  Map<String, dynamic> drug, {
  TextScaler textScaler = TextScaler.noScaling,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(390, 844),
          textScaler: textScaler,
        ),
        child: DrugDetailScreen(drug: drug),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<Map<String, dynamic>> rawCatalog;

  setUpAll(() async {
    rawCatalog = await _loadRawCatalog();
  });

  group('DrugDetailScreen safety warnings and product metadata', () {
    testWidgets('renders full peringatan above tab bar for all 40 catalog entries', (tester) async {
      expect(rawCatalog.length, 40);

      for (final raw in rawCatalog) {
        final drug = Map<String, dynamic>.from(raw)
          ..['nama'] = raw['nama_obat']
          ..['organik'] = raw['kategori'] == 'Organik';

        await _pumpDetailScreen(tester, drug);

        final warningCard = find.byKey(const Key('drug_safety_warning_card'));
        final tabBar = find.byKey(const Key('drug_detail_tab_bar'));

        expect(warningCard, findsOneWidget,
            reason: 'Safety warning card missing for ${drug['id']}');
        expect(find.text(drug['peringatan'] as String), findsOneWidget,
            reason: 'Full peringatan text missing for ${drug['id']}');

        final warningBottom = tester.getBottomLeft(warningCard).dy;
        final tabTop = tester.getTopLeft(tabBar).dy;
        expect(warningBottom, lessThanOrEqualTo(tabTop),
            reason: 'Warning card must appear above tab bar for ${drug['id']}');
      }
    });

    testWidgets('highlights severe warnings (SANGAT TOKSIK & DILARANG) with high-contrast red emphasis', (tester) async {
      final lannate = rawCatalog.firstWhere((d) => d['id'] == 'INS-008');
      await _pumpDetailScreen(tester, lannate);

      expect(find.text('Peringatan Bahaya Tinggi'), findsOneWidget);
      expect(find.text('BAHAYA'), findsOneWidget);
      expect(find.text(lannate['peringatan'] as String), findsOneWidget);

      final container = tester.widget<Container>(
        find.byKey(const Key('drug_safety_warning_card')),
      );
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, Colors.red.shade50);

      final confidor = rawCatalog.firstWhere((d) => d['id'] == 'INS-002');
      await _pumpDetailScreen(tester, confidor);
      expect(find.text('Peringatan Bahaya Tinggi'), findsOneWidget);
      expect(find.text('BAHAYA'), findsOneWidget);

      final mitac = rawCatalog.firstWhere((d) => d['id'] == 'AKA-001');
      await _pumpDetailScreen(tester, mitac);
      expect(find.text('Peringatan Bahaya Tinggi'), findsOneWidget);
      expect(find.text('BAHAYA'), findsOneWidget);
      final mitacContainer = tester.widget<Container>(
        find.byKey(const Key('drug_safety_warning_card')),
      );
      expect((mitacContainer.decoration! as BoxDecoration).color, Colors.red.shade50);
    });

    test('classifies exactly the expected 8 severe products across all 40 catalog entries', () {
      expect(rawCatalog.length, 40);

      const expectedSevereIds = {
        'FNG-009',
        'INS-001',
        'INS-002',
        'INS-007',
        'INS-008',
        'INS-010',
        'AKA-001',
        'AKA-004',
      };

      final actualSevereIds = <String>{};
      for (final raw in rawCatalog) {
        final id = raw['id'] as String;
        final warning = raw['peringatan'] as String;
        final isSevere = DrugDetailScreen.isSevereWarning(warning);

        if (isSevere) {
          actualSevereIds.add(id);
        }

        expect(
          isSevere,
          expectedSevereIds.contains(id),
          reason: 'Unexpected isSevereWarning=$isSevere for $id: "$warning"',
        );
      }

      expect(actualSevereIds, expectedSevereIds);
      expect(actualSevereIds.length, 8);
      expect(rawCatalog.length - actualSevereIds.length, 32);
    });

    test('isSevereWarning handles negated, safe, and mixed multi-sentence clauses accurately', () {
      expect(
        DrugDetailScreen.isSevereWarning('Tidak berbahaya bagi manusia dan hewan berdarah panas.'),
        isFalse,
      );
      expect(
        DrugDetailScreen.isSevereWarning('Tidak toksik bagi mamalia.'),
        isFalse,
      );
      expect(
        DrugDetailScreen.isSevereWarning(
          'Aman bagi manusia, mamalia, dan serangga non-target. Dapat sedikit toksik bagi serangga air.',
        ),
        isFalse,
      );
      expect(
        DrugDetailScreen.isSevereWarning(
          'Aman bagi tanaman. Toksik bagi mamalia dan burung.',
        ),
        isTrue,
      );
      expect(
        DrugDetailScreen.isSevereWarning(
          'Tidak berbahaya bagi ikan; berbahaya bagi manusia jika terhirup.',
        ),
        isTrue,
      );
    });

    testWidgets('renders standard precaution styling for non-severe warnings', (tester) async {
      final biomax = rawCatalog.firstWhere((d) => d['id'] == 'ORG-001');
      await _pumpDetailScreen(tester, biomax);

      expect(find.text('Peringatan Keamanan'), findsOneWidget);
      expect(find.text('BAHAYA'), findsNothing);
      expect(find.text(biomax['peringatan'] as String), findsOneWidget);

      final container = tester.widget<Container>(
        find.byKey(const Key('drug_safety_warning_card')),
      );
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.color, const Color(0xFFFFF8E1));
    });

    testWidgets('preserves Indonesian decimal commas in Bahan Aktif quick info card', (tester) async {
      final melodyDuo = rawCatalog.firstWhere((d) => d['id'] == 'FNG-011');
      await _pumpDetailScreen(tester, melodyDuo);

      expect(
        find.text('Iprovalikarb 5,5% + Propineb 61,25%'),
        findsNWidgets(2), // Quick info card + Deskripsi tab Bahan Aktif Lengkap
      );
      expect(find.text('Iprovalikarb 5'), findsNothing);

      final biomax = rawCatalog.firstWhere((d) => d['id'] == 'ORG-001');
      await _pumpDetailScreen(tester, biomax);

      expect(
        find.text('Bacillus thuringiensis var. kurstaki 3,2%'),
        findsNWidgets(2),
      );
      expect(find.text('Bacillus thuringiensis var. kurstaki 3'), findsNothing);
    });

    testWidgets('shows green Organik badge from organik flag or kategori fallback', (tester) async {
      final rawOrg = Map<String, dynamic>.from(
        rawCatalog.firstWhere((d) => d['id'] == 'ORG-001'),
      );
      rawOrg.remove('organik');

      // Raw unnormalized map (no 'organik' key, only kategori == 'Organik')
      await _pumpDetailScreen(tester, rawOrg);
      expect(find.byIcon(Icons.eco), findsOneWidget);

      // Normalized map (organik: true)
      final normalizedOrg = Map<String, dynamic>.from(rawOrg)..['organik'] = true;
      await _pumpDetailScreen(tester, normalizedOrg);
      expect(find.byIcon(Icons.eco), findsOneWidget);

      // Non-organic product must not show Organik badge
      final lannate = rawCatalog.firstWhere((d) => d['id'] == 'INS-008');
      await _pumpDetailScreen(tester, lannate);
      expect(find.byIcon(Icons.eco), findsNothing);
    });

    testWidgets('displays label verification and PPL disclaimer above Beli Obat button', (tester) async {
      final lannate = rawCatalog.firstWhere((d) => d['id'] == 'INS-008');
      await _pumpDetailScreen(tester, lannate);

      final disclaimer = find.byKey(const Key('buy_bar_safety_disclaimer'));
      final buyButton = find.text('Beli Obat');

      expect(disclaimer, findsOneWidget);
      expect(buyButton, findsOneWidget);
      expect(find.textContaining('label'), findsWidgets);
      expect(find.textContaining('PPL'), findsOneWidget);
      expect(find.textContaining('sebelum digunakan'), findsOneWidget);
      expect(find.textContaining('sebelum aplikasi'), findsNothing);

      expect(
        tester.getBottomLeft(disclaimer).dy,
        lessThanOrEqualTo(tester.getTopLeft(buyButton).dy),
      );

      // Without link_pembelian, buy bar is omitted
      final noLink = Map<String, dynamic>.from(lannate)..remove('link_pembelian');
      await _pumpDetailScreen(tester, noLink);
      expect(find.byKey(const Key('buy_bar_safety_disclaimer')), findsNothing);
      expect(find.text('Beli Obat'), findsNothing);
    });

    testWidgets('does not overflow across text scales', (tester) async {
      final lannate = rawCatalog.firstWhere((d) => d['id'] == 'INS-008');
      for (final scale in [1.0, 1.3, 1.5]) {
        await _pumpDetailScreen(
          tester,
          lannate,
          textScaler: TextScaler.linear(scale),
        );
        expect(tester.takeException(), isNull);
      }
    });
  });
}
