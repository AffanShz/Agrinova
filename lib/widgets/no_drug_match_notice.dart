import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:agrinova/data/repositories/drug_repository.dart';

/// Kartu pemberitahuan saat penyakit non-sehat tidak memiliki produk obat
/// yang cocok di katalog atau merupakan penyakit virus.
class NoDrugMatchNotice extends StatelessWidget {
  final String plantType;
  final List<String> diseaseLabels;
  final String? diseaseCode;

  const NoDrugMatchNotice({
    super.key,
    required this.plantType,
    required this.diseaseLabels,
    this.diseaseCode,
  });

  /// Helper bersama untuk menentukan apakah pemberitahuan kosong perlu ditampilkan
  /// pada layar scanner maupun riwayat.
  static bool shouldShow({
    required String diseaseLabel,
    required List<Map<String, dynamic>> recommendedDrugs,
    bool isLoading = false,
    bool catalogLoadFailed = false,
  }) {
    if (isLoading || catalogLoadFailed) return false;
    if (recommendedDrugs.isNotEmpty) return false;

    final normalized = diseaseLabel.trim().toLowerCase();
    if (normalized.isEmpty ||
        normalized == 'tidak diketahui' ||
        normalized == 'tidak terdeteksi' ||
        normalized.contains('sehat') ||
        normalized.contains('healthy')) {
      return false;
    }

    return true;
  }

  @override
  Widget build(BuildContext context) {
    final isViral = DrugRepository.isViralDisease(
      plantType: plantType,
      diseaseLabels: diseaseLabels,
      diseaseCode: diseaseCode,
    );

    final bgColor =
        isViral ? const Color(0xFFFFF3E0) : const Color(0xFFF1F8E9);
    final borderColor =
        isViral ? Colors.deepOrange.shade300 : Colors.green.shade300;
    final accentColor =
        isViral ? Colors.deepOrange.shade800 : const Color(0xFF2E7D32);

    return Container(
      key: Key(isViral ? 'viral_disease_notice' : 'no_matching_drug_notice'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1.2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              isViral
                  ? Icons.coronavirus_outlined
                  : Icons.support_agent_outlined,
              color: accentColor,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isViral
                      ? 'scanner.viral_notice_title'.tr()
                      : 'scanner.no_drug_match_title'.tr(),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: accentColor,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  isViral
                      ? 'scanner.viral_notice_body'.tr()
                      : 'scanner.no_drug_match_body'.tr(),
                  style: TextStyle(
                    fontSize: 13.5,
                    color: Colors.grey.shade800,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
