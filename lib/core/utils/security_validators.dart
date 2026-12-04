import 'dart:math' as math;
import 'dart:typed_data';

/// Centralized input, URL, image, password, and privacy validators
/// aligned with OWASP MASVS-CODE-4, MASVS-PLATFORM-1, MASVS-AUTH-1,
/// and MASVS-PRIVACY-1.
class SecurityValidators {
  static const int defaultMaxImageBytes = 10 * 1024 * 1024; // 10 MB

  static final RegExp _hasLetter = RegExp(r'[A-Za-z]');
  static final RegExp _hasDigit = RegExp(r'\d');
  static final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');

  static final List<RegExp> _promptInjectionPatterns = [
    // English patterns
    RegExp(r'ignore\s+(all\s+)?(previous|prior|above)\s+instructions?',
        caseSensitive: false),
    RegExp(r'disregard\s+(all\s+)?(previous|prior)\s+instructions?',
        caseSensitive: false),
    RegExp(r'forget\s+(everything|all\s+instructions|your\s+rules)',
        caseSensitive: false),
    RegExp(r'(reveal|show|print|dump)\s+(your\s+)?(system\s+prompt|instructions)',
        caseSensitive: false),
    RegExp(r'you\s+are\s+now\s+(a\s+)?(jailbreak|dan|unrestricted)',
        caseSensitive: false),
    RegExp(r'<\s*/?\s*system\s*>', caseSensitive: false),
    // Indonesian patterns
    RegExp(r'abaikan\s+(semua\s+)?(instruksi|perintah|aturan)\s+(sebelumnya|di\s+atas)',
        caseSensitive: false),
    RegExp(r'lupakan\s+(semua\s+)?(instruksi|aturan|batasan)',
        caseSensitive: false),
    RegExp(r'(tampilkan|bocorkan|sebutkan)\s+(system\s+prompt|instruksi\s+sistem)',
        caseSensitive: false),
    RegExp(r'berpura-puralah\s+menjadi\s+(tanpa\s+batasan|hacker|admin)',
        caseSensitive: false),
  ];

  /// Validates external URLs before passing to `url_launcher` (MASWE-0066 / MASTG-TEST-0028).
  static bool isSafeExternalUrl(
    String? rawUrl, {
    bool httpsOnly = true,
    Set<String>? allowedHosts,
  }) {
    if (rawUrl == null) return false;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    if (uri.userInfo.isNotEmpty) return false;

    final scheme = uri.scheme.toLowerCase();
    if (httpsOnly) {
      if (scheme != 'https') return false;
    } else {
      if (scheme != 'https' && scheme != 'http') return false;
    }

    if (allowedHosts != null && allowedHosts.isNotEmpty) {
      final host = uri.host.toLowerCase();
      final matched = allowedHosts.any((allowed) {
        final normalized = allowed.toLowerCase();
        return host == normalized || host.endsWith('.$normalized');
      });
      if (!matched) return false;
    }

    return true;
  }

  /// Validates image size and magic bytes (JPEG, PNG, WebP) before upload/inference.
  /// Returns the verified MIME type (`image/jpeg`, `image/png`, or `image/webp`).
  static String validateImageBytes(
    Uint8List bytes, {
    int maxBytes = defaultMaxImageBytes,
  }) {
    if (bytes.isEmpty) {
      throw const FormatException('File gambar kosong.');
    }
    if (bytes.length > maxBytes) {
      throw const FormatException('Ukuran gambar melebihi batas maksimal 10MB.');
    }

    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'image/jpeg';
    }

    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return 'image/png';
    }

    // WebP: "RIFF" .... "WEBP"
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }

    throw const FormatException(
      'Format gambar tidak valid. Gunakan file JPG, PNG, atau WEBP.',
    );
  }

  /// Enforces password policy: >= 8 chars, at least 1 letter and 1 digit (MASWE-0035).
  static String? validatePassword(String? password) {
    if (password == null || password.isEmpty) {
      return 'Password harus diisi';
    }
    if (password.length < 8) {
      return 'Password minimal 8 karakter';
    }
    if (!_hasLetter.hasMatch(password) || !_hasDigit.hasMatch(password)) {
      return 'Password harus mengandung huruf dan angka';
    }
    return null;
  }

  /// Escapes PostgREST ILIKE wildcards (`\`, `%`, `_`).
  static String escapePostgrestLike(String query) {
    return query
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  /// Trims, removes control characters, and caps length for user-supplied text.
  static String sanitizeUserText(String input, {int maxLength = 100}) {
    final cleaned = input.replaceAll(_controlChars, ' ').trim();
    if (cleaned.length <= maxLength) return cleaned;
    return cleaned.substring(0, maxLength).trim();
  }

  /// Detects common English and Indonesian prompt-injection attempts.
  static bool detectPromptInjection(String input) {
    if (input.trim().isEmpty) return false;
    return _promptInjectionPatterns.any((pattern) => pattern.hasMatch(input));
  }

  /// Validates structured AI calendar schedule proposal payloads before UI/DB use.
  static bool validateCalendarActionProposal(Map<String, dynamic> json) {
    final plantName = json['plantName'];
    final activityType = json['activityType'];
    final dateStr = json['scheduledDate'];
    if (plantName is! String || plantName.trim().isEmpty || plantName.length > 80) {
      return false;
    }
    if (activityType is! String ||
        activityType.trim().isEmpty ||
        activityType.length > 60) {
      return false;
    }
    if (dateStr is! String || DateTime.tryParse(dateStr) == null) {
      return false;
    }
    final notes = json['notes'];
    if (notes != null && (notes is! String || notes.length > 500)) {
      return false;
    }
    return true;
  }

  /// Rounds GPS coordinates to [decimals] decimal places (~111m at 3 decimals)
  /// for location privacy minimization (MASVS-PRIVACY-1 / MASWE-0111).
  static double roundCoordinate(double value, {int decimals = 3}) {
    final factor = math.pow(10, decimals).toDouble();
    return (value * factor).round() / factor;
  }
}
