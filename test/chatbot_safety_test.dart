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

      // Must prohibit antibiotic pesticides (streptomycin)
      expect(lower, contains('antibiotik'));
      expect(lower, contains('streptomisin'));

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
