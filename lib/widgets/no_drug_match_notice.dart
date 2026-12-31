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

    if (diseaseLabel.trim().isEmpty ||
        DrugRepository.isHealthyOrUndetectedLabel(diseaseLabel)) {
      return false;
    }

    return true;
  }

  @override
  Widget build(BuildContext context) {
    final isUncertain =
        diseaseLabels.any(DrugRepository.isUncertainDiagnosisLabel);
    final isViral = !isUncertain &&
        DrugRepository.isViralDisease(
          plantType: plantType,
          diseaseLabels: diseaseLabels,
          diseaseCode: diseaseCode,
        );

    final bgColor = isUncertain
        ? const Color(0xFFFFF8E1)
        : isViral
            ? const Color(0xFFFFF3E0)
            : const Color(0xFFF1F8E9);
    final borderColor = isUncertain
        ? Colors.amber.shade400
        : isViral
            ? Colors.deepOrange.shade300
            : Colors.green.shade300;
    final accentColor = isUncertain
        ? Colors.amber.shade900
        : isViral
            ? Colors.deepOrange.shade800
            : const Color(0xFF2E7D32);
    final noticeKey = isUncertain
        ? 'uncertain_diagnosis_notice'
        : isViral
            ? 'viral_disease_notice'
            : 'no_matching_drug_notice';
    final iconData = isUncertain
        ? Icons.help_outline_rounded
        : isViral
            ? Icons.coronavirus_outlined
            : Icons.support_agent_outlined;
    final titleText = isUncertain
        ? 'scanner.uncertain_diagnosis_title'.tr()
        : isViral
            ? 'scanner.viral_notice_title'.tr()
            : 'scanner.no_drug_match_title'.tr();
    final bodyText = isUncertain
        ? 'scanner.uncertain_diagnosis_body'.tr()
        : isViral
            ? 'scanner.viral_notice_body'.tr()
            : 'scanner.no_drug_match_body'.tr();

    return Container(
      key: Key(noticeKey),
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
              iconData,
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
                  titleText,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: accentColor,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  bodyText,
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
