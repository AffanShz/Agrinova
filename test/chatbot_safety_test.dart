import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agrinova/data/models/chat_message.dart';
import 'package:agrinova/data/repositories/chatbot_repository.dart';
import 'package:agrinova/data/repositories/drug_repository.dart';
import 'package:agrinova/features/chatbot/widgets/chat_bubble.dart';
import 'package:agrinova/features/chatbot/widgets/recommended_drugs_list.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Chatbot pesticide safety rules', () {
    test('system prompt excludes Agrimycin and includes regulatory restrictions',
        () {
      final prompt = ChatbotRepository.systemPromptForTesting;
      final lower = prompt.toLowerCase();

      // Must not list Agrimycin anywhere
      expect(lower, isNot(contains('agrimycin')));

      // Must narrow prohibition specifically to streptomycin (not all antibiotics,
      // since Bacteriosin 10 SP is listed in the catalog)
      expect(lower, contains('streptomisin'));
      expect(lower, isNot(contains('berbahan aktif antibiotik')));
      expect(lower, contains('bacteriosin'));

      // Must prohibit chlorpyrifos (Dursban, Pyrinex) and methomyl (Lannate) for rice
      expect(lower, contains('klorpirifos'));
      expect(lower, contains('dursban'));
      expect(lower, contains('pyrinex'));
      expect(lower, contains('metomil'));
      expect(lower, contains('lannate'));
      expect(lower, contains('padi'));

      // Must omit tag when no product is suitable and not make tag mandatory
      expect(prompt, isNot(contains('TAG REKOMENDASI OBAT MANDATORI')));
      expect(prompt, isNot(contains('KAMU WAJIB MENYERTAKAN TAG REKOMENDASI OBAT')));
      expect(lower, contains('jangan menyertakan tag'));
    });

    test(
        'findDrugsFromContent returns empty list for untagged text mentioning klorpirifos, metomil, biji, or product names',
        () async {
      DrugCatalogLoader.clearCache();
      final repo = DrugRepository();
      final catalog = await repo.fetchDrugs();

      expect(
        DrugCatalogLoader.findDrugsFromContent(
          'Untuk padi dilarang memakai klorpirifos atau metomil.',
          catalog,
        ),
        isEmpty,
      );
      expect(
        DrugCatalogLoader.findDrugsFromContent(
          'Gunakan biji dan benih sehat agar tanaman terhindar dari penyakit.',
          catalog,
        ),
        isEmpty,
      );
      expect(
        DrugCatalogLoader.findDrugsFromContent(
          'Dursban 200 EC, Lannate 40 SP, Pyrinex 480 EC, dan Dithane M-45 disebutkan tanpa tag.',
          catalog,
        ),
        isEmpty,
      );
    });

    test(
        'findDrugsFromContent filters out tagged klorpirifos and metomil when message mentions padi or rice as a whole word',
        () async {
      DrugCatalogLoader.clearCache();
      final repo = DrugRepository();
      final catalog = await repo.fetchDrugs();

      final padiFiltered = DrugCatalogLoader.findDrugsFromContent(
        'Untuk tanaman Padi yang terserang hama. [RECOMMENDED_DRUGS: Dursban 200 EC, Lannate 40 SP, Pyrinex 480 EC, Regent 50 SC]',
        catalog,
      );
      expect(padiFiltered.map((d) => d['id']).toList(), equals(['INS-001']));

      final riceFiltered = DrugCatalogLoader.findDrugsFromContent(
        'For rice pest management. [RECOMMENDED_DRUGS: Dursban 200 EC, Lannate 40 SP, Pyrinex 480 EC]',
        catalog,
      );
      expect(riceFiltered, isEmpty);

      // Non-rice crop or non-whole-word substring ('dipadatkan', 'price') should still allow tagged products
      final tomatoAllowed = DrugCatalogLoader.findDrugsFromContent(
        'Untuk hama tomat dengan tanah dipadatkan dan price terjangkau. [RECOMMENDED_DRUGS: Dursban 200 EC, Lannate 40 SP]',
        catalog,
      );
      expect(
        tomatoAllowed.map((d) => d['id']).toSet(),
        equals({'INS-007', 'INS-008'}),
      );
    });

    test('findDrugsFromContent returns empty list when tag names Agrimycin 15 WP',
        () async {
      DrugCatalogLoader.clearCache();
      final repo = DrugRepository();
      final catalog = await repo.fetchDrugs();

      expect(catalog.any((d) => d['id'] == 'BAK-001'), isFalse);

      final matched = DrugCatalogLoader.findDrugsFromContent(
        'Untuk hawar daun bakteri, hindari antibiotik. [RECOMMENDED_DRUGS: Agrimycin 15 WP]',
        catalog,
      );
      expect(matched, isEmpty);

      // Even if a raw catalog containing BAK-001 were passed directly,
      // defense-in-depth must still filter out status_izin == dilarang.
      final rawWithProhibited = [
        ...catalog,
        {
          'id': 'BAK-001',
          'nama_obat': 'Agrimycin 15 WP',
          'kategori': 'Bakterisida',
          'bahan_aktif': 'Streptomisin Sulfat 15%',
          'status_izin': 'dilarang',
        },
      ];
      final matchedFromRaw = DrugCatalogLoader.findDrugsFromContent(
        '[RECOMMENDED_DRUGS: Agrimycin 15 WP]',
        rawWithProhibited,
      );
      expect(matchedFromRaw, isEmpty);
    });

    testWidgets('ChatBubble renders no RecommendedDrugsList card for Agrimycin tag',
        (tester) async {
      DrugCatalogLoader.clearCache();
      final message = ChatMessage(
        id: 'bot-1',
        role: MessageRole.bot,
        content:
            'Pestisida antibiotik tidak direkomendasikan. [RECOMMENDED_DRUGS: Agrimycin 15 WP]',
        timestamp: DateTime(2026, 6, 1, 8, 0),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ChatBubble(message: message),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(RecommendedDrugsList), findsNothing);
      expect(find.textContaining('Agrimycin'), findsNothing);
    });
  });
}
