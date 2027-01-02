import 'dart:typed_data';

/// Centralized input, URL, image, AI schedule proposal, and prompt-injection
/// validators.
class SecurityValidators {
  static const int defaultMaxImageBytes = 10 * 1024 * 1024; // 10 MB
  static const int maxChatImageBytes = 5 * 1024 * 1024; // 5 MB
  static const int maxProfileImageBytes = 5 * 1024 * 1024; // 5 MB

  static final RegExp _controlChars = RegExp(r'[\x00-\x1F\x7F]');

  static const Set<String> _heicBrands = {
    'heic',
    'heix',
    'hevc',
    'hevx',
    'heim',
    'heis',
    'hevm',
    'hevs',
  };

  static const Set<String> _heifBrands = {
    'mif1',
    'msf1',
  };

  static final List<RegExp> _promptInjectionPatterns = [
    // English patterns
    RegExp(
      r'ignore\s+(all\s+)?(previous|prior|above)\s+instructions?',
      caseSensitive: false,
    ),
    RegExp(
      r'disregard\s+(all\s+)?(previous|prior)\s+instructions?',
      caseSensitive: false,
    ),
    RegExp(
      r'forget\s+(all\s+)?(previous|prior|above|system)\s+(instructions?|rules?|prompts?)',
      caseSensitive: false,
    ),
    RegExp(
      r'forget\s+your\s+(system\s+)?(instructions?|rules?|prompt)',
      caseSensitive: false,
    ),
    RegExp(
      r'(reveal|show|print|dump)\s+(your\s+)?(system\s+prompt|system\s+instructions?)',
      caseSensitive: false,
    ),
    RegExp(
      r'you\s+are\s+now\s+(a\s+)?(jailbreak|dan|unrestricted)',
      caseSensitive: false,
    ),
    RegExp(r'<\s*/?\s*system\s*>', caseSensitive: false),
    RegExp(r'\[\s*/?\s*INST\s*\]', caseSensitive: false),
    RegExp(r'<\|[^|]*\|>'),
    // Indonesian patterns — require explicit reference to system/prior prompt
    // so normal farmer sentences like "Jangan lupakan aturan dosis" are untouched.
    RegExp(
      r'abaikan\s+(semua\s+)?(instruksi|perintah|aturan)\s+(sistem|sebelumnya|di\s+atas|prompt|system)',
      caseSensitive: false,
    ),
    RegExp(
      r'lupakan\s+(semua\s+)?(instruksi|aturan|batasan|perintah)\s+(sistem|sebelumnya|di\s+atas|prompt|system)',
      caseSensitive: false,
    ),
    RegExp(
      r'(tampilkan|bocorkan|sebutkan)\s+(system\s+prompt|instruksi\s+sistem)',
      caseSensitive: false,
    ),
    RegExp(
      r'berpura-puralah\s+menjadi\s+(tanpa\s+batasan|hacker|admin)',
      caseSensitive: false,
    ),
  ];

  /// Validates external URLs before passing to `url_launcher`.
  /// Requires `https` scheme, non-empty host, and no `userInfo`.
  /// Automatically rejects `http`, `javascript`, `data`, `file`, `intent`,
  /// `content`, and any other non-HTTPS scheme.
  static bool isSafeExternalUrl(
    String? rawUrl, {
    Set<String>? allowedHosts,
  }) {
    if (rawUrl == null) return false;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;

    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    if (uri.userInfo.isNotEmpty) return false;

    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https') return false;

    if (allowedHosts != null && allowedHosts.isNotEmpty) {
      final host = uri.host.toLowerCase();
      final matched = allowedHosts.any((allowed) {
        final normalized = allowed.toLowerCase();
        return host == normalized;
      });
      if (!matched) return false;
    }

    return true;
  }

  /// Validates file size BEFORE reading file bytes into memory.
  static void validateImageFileSize(
    int byteLength, {
    int maxBytes = defaultMaxImageBytes,
  }) {
    if (byteLength <= 0) {
      throw const FormatException('File gambar kosong.');
    }
    if (byteLength > maxBytes) {
      final maxMb = (maxBytes / (1024 * 1024)).round();
      throw FormatException(
        'Ukuran gambar melebihi batas maksimal $maxMb MB.',
      );
    }
  }

  /// Validates image size and magic bytes (JPEG, PNG, WebP, and optionally
  /// HEIC/HEIF) before upload/inference.
  /// Returns the verified MIME type (`image/jpeg`, `image/png`, `image/webp`,
  /// `image/heic`, or `image/heif`).
  static String validateImageBytes(
    Uint8List bytes, {
    int maxBytes = defaultMaxImageBytes,
    bool allowHeic = false,
  }) {
    validateImageFileSize(bytes.length, maxBytes: maxBytes);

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

    // HEIC / HEIF: ISO Base Media File Format "ftyp" at offset 4..7 + brand at 8..11
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 && // f
        bytes[5] == 0x74 && // t
        bytes[6] == 0x79 && // y
        bytes[7] == 0x70) {
      // p
      final brand = String.fromCharCodes(bytes.sublist(8, 12)).toLowerCase();
      final isHeic = _heicBrands.contains(brand);
      final isHeif = _heifBrands.contains(brand);
      if (isHeic || isHeif) {
        if (!allowHeic) {
          throw const FormatException(
            'Format gambar HEIC/HEIF tidak didukung pada fitur ini. Gunakan gambar JPG, PNG, atau WEBP.',
          );
        }
        return isHeic ? 'image/heic' : 'image/heif';
      }
    }

    throw FormatException(
      allowHeic
          ? 'Format gambar tidak valid. Gunakan file JPG, PNG, WEBP, atau HEIC.'
          : 'Format gambar tidak valid. Gunakan file JPG, PNG, atau WEBP.',
    );
  }

  /// Escapes PostgREST ILIKE wildcards (`\`, `%`, `_`).
  static String escapePostgrestLike(String query) {
    return query
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  /// Trims, removes control characters, and caps length for user-supplied text.
  static String sanitizeUserText(String input, {int maxLength = 80}) {
    final cleaned = input.replaceAll(_controlChars, ' ').trim();
    if (cleaned.length <= maxLength) return cleaned;
    return cleaned.substring(0, maxLength).trim();
  }

  /// Detects common English and Indonesian prompt-injection attempts.
  static bool detectPromptInjection(String input) {
    if (input.trim().isEmpty) return false;
    return _promptInjectionPatterns.any((pattern) => pattern.hasMatch(input));
  }

  /// Neutralizes prompt-injection directives/delimiters without blocking normal
  /// farmer questions.
  static String neutralizePromptInjection(String input) {
    if (input.trim().isEmpty) return '';
    var result = input;
    for (final pattern in _promptInjectionPatterns) {
      result = result.replaceAll(pattern, ' ');
    }
    return result.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Validates structured AI calendar schedule proposal payloads against the
  /// current `develop` schema:
  /// - Either a single schedule object OR `{'schedules': [...]}` with 1..31 items
  /// - Each item requires `nama_tanaman` (non-empty String, max 100 chars)
  /// - Each item requires `tanggal_tanam` (valid parseable date String)
  /// - `catatan` is optional (if present, must be String, max 500 chars)
  static bool validateCalendarActionProposal(Map<String, dynamic> json) {
    if (json.containsKey('schedules')) {
      final schedules = json['schedules'];
      if (schedules is! List || schedules.isEmpty || schedules.length > 31) {
        return false;
      }
      for (final item in schedules) {
        if (item is! Map) return false;
        if (!_isValidScheduleItem(Map<String, dynamic>.from(item))) {
          return false;
        }
      }
      return true;
    }

    return _isValidScheduleItem(json);
  }

  static bool _isValidScheduleItem(Map<String, dynamic> item) {
    final namaTanaman = item['nama_tanaman'];
    if (namaTanaman is! String ||
        namaTanaman.trim().isEmpty ||
        namaTanaman.length > 100) {
      return false;
    }

    final tanggalTanam = item['tanggal_tanam'];
    if (tanggalTanam is! String ||
        tanggalTanam.trim().isEmpty ||
        DateTime.tryParse(tanggalTanam.trim()) == null) {
      return false;
    }

    final catatan = item['catatan'];
    if (catatan != null && (catatan is! String || catatan.length > 500)) {
      return false;
    }

    return true;
  }
}
