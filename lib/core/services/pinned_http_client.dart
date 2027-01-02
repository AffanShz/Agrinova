import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Thrown when a network request violates transport or certificate pinning policy.
class SecurityNetworkException implements Exception {
  final String message;
  const SecurityNetworkException(this.message);

  @override
  String toString() => 'SecurityNetworkException: $message';
}

/// Hardened HTTP client enforcing HTTPS-only transport, connect/request timeouts,
/// and optional SHA-256 certificate pinning (disabled by default via empty [hostPins]).
class PinnedHttpClient extends http.BaseClient {
  static const Duration defaultConnectTimeout = Duration(seconds: 15);
  static const Duration defaultRequestTimeout = Duration(seconds: 45);

  final Map<String, Set<String>> hostPins;
  final Duration connectTimeout;
  final Duration requestTimeout;
  final HttpClient? _customHttpClient;
  final bool _ownsInnerClient;
  late final http.Client _inner;

  PinnedHttpClient({
    Map<String, Set<String>>? hostPins,
    this.connectTimeout = defaultConnectTimeout,
    this.requestTimeout = defaultRequestTimeout,
    HttpClient? httpClient,
    http.Client? innerClient,
  })  : hostPins = hostPins ?? const {},
        _customHttpClient = httpClient,
        _ownsInnerClient = innerClient == null && httpClient == null {
    if (innerClient != null) {
      _inner = innerClient;
    } else {
      final client = _customHttpClient ??
          (HttpClient(context: SecurityContext.defaultContext)
            ..connectionTimeout = connectTimeout);
      _inner = IOClient(client);
    }
  }

  /// Computes lowercase hex SHA-256 fingerprint of DER-encoded X.509 bytes.
  static String sha256Fingerprint(List<int> derBytes) {
    return sha256.convert(derBytes).toString().toLowerCase();
  }

  /// Constant-time string comparison to prevent timing side-channels.
  static bool constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Resolves pin set for exact [host] or wildcard/suffix domain match.
  static Set<String>? pinsForHost(
    String host,
    Map<String, Set<String>> hostPins,
  ) {
    if (hostPins.isEmpty) return null;
    final normalizedHost = host.toLowerCase();
    if (hostPins.containsKey(normalizedHost)) {
      return hostPins[normalizedHost];
    }
    for (final entry in hostPins.entries) {
      final key = entry.key.toLowerCase();
      if (normalizedHost.endsWith('.$key')) {
        return entry.value;
      }
    }
    return null;
  }

  /// Verifies peer certificate [derBytes] against [hostPins] for [host].
  /// Returns `true` if no pins are configured for [host] or if a pin matches.
  static bool verifyPin({
    required String host,
    required List<int> derBytes,
    required Map<String, Set<String>> hostPins,
  }) {
    final expectedPins = pinsForHost(host, hostPins);
    if (expectedPins == null || expectedPins.isEmpty) {
      return true;
    }
    final actual = sha256Fingerprint(derBytes);
    for (final expected in expectedPins) {
      if (constantTimeEquals(actual, expected.toLowerCase())) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final scheme = request.url.scheme.toLowerCase();
    if (scheme != 'https' || request.url.host.isEmpty) {
      // Never include host, path, or query parameters in the exception message.
      final reason = scheme != 'https'
          ? 'skema tidak aman (${scheme.isEmpty ? 'kosong' : scheme})'
          : 'host kosong';
      throw SecurityNetworkException(
        'Permintaan jaringan ditolak: $reason.',
      );
    }

    final requiredPins = pinsForHost(request.url.host, hostPins);
    if (requiredPins != null && requiredPins.isNotEmpty) {
      return _sendWithPinning(request, requiredPins);
    }

    return _inner.send(request).timeout(requestTimeout);
  }

  Future<http.StreamedResponse> _sendWithPinning(
    http.BaseRequest request,
    Set<String> requiredPins,
  ) async {
    final ioClient = _customHttpClient ??
        (HttpClient(context: SecurityContext.defaultContext)
          ..connectionTimeout = connectTimeout);
    try {
      final ioRequest = await ioClient
          .openUrl(request.method, request.url)
          .timeout(connectTimeout);
      request.headers.forEach((name, value) {
        ioRequest.headers.set(name, value);
      });
      final bodyBytes = await request.finalize().toBytes();
      if (bodyBytes.isNotEmpty) {
        ioRequest.add(bodyBytes);
      }

      final ioResponse = await ioRequest.close().timeout(requestTimeout);
      final cert = ioResponse.certificate;
      if (cert == null ||
          !verifyPin(
            host: request.url.host,
            derBytes: cert.der,
            hostPins: {request.url.host.toLowerCase(): requiredPins},
          )) {
        await ioResponse.drain<void>();
        throw const SecurityNetworkException(
          'Verifikasi sertifikat server gagal.',
        );
      }

      final headers = <String, String>{};
      ioResponse.headers.forEach((name, values) {
        headers[name] = values.join(',');
      });

      return http.StreamedResponse(
        ioResponse,
        ioResponse.statusCode,
        contentLength:
            ioResponse.contentLength == -1 ? null : ioResponse.contentLength,
        request: request,
        headers: headers,
        isRedirect: ioResponse.isRedirect,
        reasonPhrase: ioResponse.reasonPhrase,
      );
    } finally {
      if (_customHttpClient == null) {
        ioClient.close();
      }
    }
  }

  @override
  void close() {
    if (_ownsInnerClient) {
      _inner.close();
    }
    super.close();
  }
}
