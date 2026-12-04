import 'dart:async';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Thrown when a network request violates transport or certificate pinning policy.
class SecurityNetworkException implements Exception {
  final String message;
  SecurityNetworkException(this.message);

  @override
  String toString() => 'SecurityNetworkException: $message';
}

/// Hardened HTTP client enforcing HTTPS-only transport, request timeouts,
/// and configurable SHA-256 certificate pinning (OWASP MASVS-NETWORK-1/2,
/// MASWE-0047/0052, MASTG-TEST-0020/0021/0022).
class PinnedHttpClient extends http.BaseClient {
  final Map<String, Set<String>> hostPins;
  final Duration timeout;
  final HttpClient? _customHttpClient;
  late final IOClient _inner;

  PinnedHttpClient({
    Map<String, Set<String>>? hostPins,
    this.timeout = const Duration(seconds: 25),
    HttpClient? httpClient,
  })  : hostPins = hostPins ?? const {},
        _customHttpClient = httpClient {
    final client = _customHttpClient ??
        (HttpClient(context: SecurityContext.defaultContext)
          ..connectionTimeout = timeout);
    _inner = IOClient(client);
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
    if (request.url.scheme.toLowerCase() != 'https' ||
        request.url.host.isEmpty) {
      throw SecurityNetworkException(
        'Cleartext or invalid URI rejected: ${request.url.scheme}',
      );
    }

    final requiredPins = pinsForHost(request.url.host, hostPins);
    if (requiredPins != null && requiredPins.isNotEmpty) {
      return _sendWithPinning(request, requiredPins);
    }

    return _inner.send(request).timeout(timeout);
  }

  Future<http.StreamedResponse> _sendWithPinning(
    http.BaseRequest request,
    Set<String> requiredPins,
  ) async {
    final ioClient = _customHttpClient ??
        (HttpClient(context: SecurityContext.defaultContext)
          ..connectionTimeout = timeout);
    try {
      final ioRequest =
          await ioClient.openUrl(request.method, request.url).timeout(timeout);
      request.headers.forEach((name, value) {
        ioRequest.headers.set(name, value);
      });
      final bodyBytes = await request.finalize().toBytes();
      if (bodyBytes.isNotEmpty) {
        ioRequest.add(bodyBytes);
      }

      final ioResponse = await ioRequest.close().timeout(timeout);
      final cert = ioResponse.certificate;
      if (cert == null ||
          !verifyPin(
            host: request.url.host,
            derBytes: cert.der,
            hostPins: {request.url.host.toLowerCase(): requiredPins},
          )) {
        await ioResponse.drain<void>();
        throw SecurityNetworkException(
          'Certificate pin verification failed for ${request.url.host}',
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
    _inner.close();
    super.close();
  }
}
