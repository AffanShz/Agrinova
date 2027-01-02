import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;

/// Thrown when a network request violates transport security policy.
class SecurityNetworkException implements Exception {
  final String message;
  const SecurityNetworkException(this.message);

  @override
  String toString() => 'SecurityNetworkException: $message';
}

/// Hardened HTTP client enforcing HTTPS-only transport (including blocking
/// `https` -> `http` redirects), connect/request timeouts with connection
/// cancellation/abort on timeout, and bounded response draining.
class SecureHttpClient extends http.BaseClient {
  static const Duration defaultConnectTimeout = Duration(seconds: 15);
  static const Duration defaultRequestTimeout = Duration(seconds: 45);
  static const Duration defaultDrainTimeout = Duration(seconds: 5);
  static const int defaultMaxRedirects = 5;

  static const Set<int> _redirectStatusCodes = {301, 302, 303, 307, 308};
  static const Set<String> _sensitiveHeaders = {
    'authorization',
    'cookie',
    'x-goog-api-key',
    'apikey',
  };

  final Duration connectTimeout;
  final Duration requestTimeout;
  final Duration drainTimeout;
  final int maxRedirects;
  final HttpClient? _customHttpClient;
  final http.Client? _innerClient;
  final bool _ownsHttpClient;
  HttpClient? _ownedHttpClient;

  SecureHttpClient({
    this.connectTimeout = defaultConnectTimeout,
    this.requestTimeout = defaultRequestTimeout,
    this.drainTimeout = defaultDrainTimeout,
    this.maxRedirects = defaultMaxRedirects,
    HttpClient? httpClient,
    http.Client? innerClient,
  })  : _customHttpClient = httpClient,
        _innerClient = innerClient,
        _ownsHttpClient = innerClient == null && httpClient == null;

  HttpClient get _ioClient {
    if (_customHttpClient != null) return _customHttpClient!;
    return _ownedHttpClient ??=
        HttpClient(context: SecurityContext.defaultContext)
          ..connectionTimeout = connectTimeout;
  }

  /// Validates that [uri] uses `https` and has a non-empty host without leaking
  /// host, path, or query parameters in the thrown [SecurityNetworkException].
  static void validateHttpsUri(Uri uri, {bool isRedirect = false}) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' || uri.host.isEmpty) {
      final reason = scheme != 'https'
          ? 'skema tidak aman (${scheme.isEmpty ? 'kosong' : scheme})'
          : 'host kosong';
      final prefix = isRedirect
          ? 'Pengalihan jaringan ditolak'
          : 'Permintaan jaringan ditolak';
      throw SecurityNetworkException('$prefix: $reason.');
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    validateHttpsUri(request.url);

    if (_innerClient != null) {
      return _sendViaInnerClient(request);
    }
    return _sendViaIoClient(request);
  }

  Future<http.StreamedResponse> _sendViaInnerClient(
    http.BaseRequest request,
  ) async {
    final bodyBytes = await request.finalize().toBytes();
    var currentUri = request.url;
    var currentMethod = request.method;
    var currentHeaders = Map<String, String>.from(request.headers);
    List<int> currentBody = bodyBytes;
    final effectiveMaxRedirects = request.maxRedirects > 0
        ? (request.maxRedirects < maxRedirects
            ? request.maxRedirects
            : maxRedirects)
        : maxRedirects;

    var redirectCount = 0;
    while (true) {
      validateHttpsUri(currentUri, isRedirect: redirectCount > 0);

      final outgoing = http.Request(currentMethod, currentUri)
        ..followRedirects = false
        ..persistentConnection = request.persistentConnection
        ..headers.addAll(currentHeaders);
      if (currentBody.isNotEmpty) {
        outgoing.bodyBytes = currentBody;
      }

      final response = await _innerClient!.send(outgoing).timeout(
        requestTimeout,
        onTimeout: () {
          throw TimeoutException(
            'Permintaan jaringan melebihi batas waktu.',
            requestTimeout,
          );
        },
      );

      final location = _findLocationHeader(response.headers);
      if (_redirectStatusCodes.contains(response.statusCode) &&
          location != null &&
          location.isNotEmpty) {
        final nextUri = _resolveRedirectUri(currentUri, location);

        if (!request.followRedirects) {
          // Even when followRedirects is false, reject downgrades to non-HTTPS
          // so callers never blindly follow or trust an insecure redirect.
          if (nextUri.scheme.toLowerCase() != 'https' || nextUri.host.isEmpty) {
            await _safeDrain(response.stream);
            validateHttpsUri(nextUri, isRedirect: true);
          }
          return response;
        }

        await _safeDrain(response.stream);
        validateHttpsUri(nextUri, isRedirect: true);

        redirectCount++;
        if (redirectCount > effectiveMaxRedirects) {
          throw const SecurityNetworkException(
            'Terlalu banyak pengalihan jaringan.',
          );
        }

        final next = _prepareRedirect(
          statusCode: response.statusCode,
          previousUri: currentUri,
          nextUri: nextUri,
          method: currentMethod,
          headers: currentHeaders,
          body: currentBody,
        );
        currentUri = nextUri;
        currentMethod = next.method;
        currentHeaders = next.headers;
        currentBody = next.body;
        continue;
      }

      return response;
    }
  }

  Future<http.StreamedResponse> _sendViaIoClient(
    http.BaseRequest request,
  ) async {
    final bodyBytes = await request.finalize().toBytes();
    var currentUri = request.url;
    var currentMethod = request.method;
    var currentHeaders = Map<String, String>.from(request.headers);
    List<int> currentBody = bodyBytes;
    final effectiveMaxRedirects = request.maxRedirects > 0
        ? (request.maxRedirects < maxRedirects
            ? request.maxRedirects
            : maxRedirects)
        : maxRedirects;

    var redirectCount = 0;
    while (true) {
      validateHttpsUri(currentUri, isRedirect: redirectCount > 0);

      HttpClientRequest? ioRequest;
      var timedOut = false;
      final deadlineTimer = Timer(requestTimeout, () {
        timedOut = true;
        ioRequest?.abort(
          TimeoutException(
            'Permintaan jaringan melebihi batas waktu.',
            requestTimeout,
          ),
        );
      });

      try {
        ioRequest = await _ioClient
            .openUrl(currentMethod, currentUri)
            .timeout(
          connectTimeout,
          onTimeout: () {
            timedOut = true;
            throw TimeoutException(
              'Koneksi jaringan melebihi batas waktu.',
              connectTimeout,
            );
          },
        );

        if (timedOut) {
          ioRequest.abort(
            TimeoutException(
              'Permintaan jaringan melebihi batas waktu.',
              requestTimeout,
            ),
          );
          throw TimeoutException(
            'Permintaan jaringan melebihi batas waktu.',
            requestTimeout,
          );
        }

        ioRequest.followRedirects = false;
        ioRequest.persistentConnection = request.persistentConnection;
        currentHeaders.forEach((name, value) {
          ioRequest!.headers.set(name, value);
        });
        if (currentBody.isNotEmpty) {
          ioRequest.contentLength = currentBody.length;
          ioRequest.add(currentBody);
        }

        final ioResponse = await ioRequest.close().timeout(
          requestTimeout,
          onTimeout: () {
            timedOut = true;
            ioRequest?.abort(
              TimeoutException(
                'Permintaan jaringan melebihi batas waktu.',
                requestTimeout,
              ),
            );
            throw TimeoutException(
              'Permintaan jaringan melebihi batas waktu.',
              requestTimeout,
            );
          },
        );

        deadlineTimer.cancel();

        final location = ioResponse.headers.value(HttpHeaders.locationHeader);
        if (_redirectStatusCodes.contains(ioResponse.statusCode) &&
            location != null &&
            location.isNotEmpty) {
          final nextUri = _resolveRedirectUri(currentUri, location);

          if (!request.followRedirects) {
            if (nextUri.scheme.toLowerCase() != 'https' ||
                nextUri.host.isEmpty) {
              await _safeDrain(ioResponse);
              validateHttpsUri(nextUri, isRedirect: true);
            }
            return _toStreamedResponse(ioResponse, request);
          }

          await _safeDrain(ioResponse);
          validateHttpsUri(nextUri, isRedirect: true);

          redirectCount++;
          if (redirectCount > effectiveMaxRedirects) {
            throw const SecurityNetworkException(
              'Terlalu banyak pengalihan jaringan.',
            );
          }

          final next = _prepareRedirect(
            statusCode: ioResponse.statusCode,
            previousUri: currentUri,
            nextUri: nextUri,
            method: currentMethod,
            headers: currentHeaders,
            body: currentBody,
          );
          currentUri = nextUri;
          currentMethod = next.method;
          currentHeaders = next.headers;
          currentBody = next.body;
          continue;
        }

        return _toStreamedResponse(ioResponse, request);
      } on TimeoutException {
        ioRequest?.abort();
        rethrow;
      } catch (e) {
        if (timedOut) {
          throw TimeoutException(
            'Permintaan jaringan melebihi batas waktu.',
            requestTimeout,
          );
        }
        rethrow;
      } finally {
        deadlineTimer.cancel();
      }
    }
  }

  http.StreamedResponse _toStreamedResponse(
    HttpClientResponse ioResponse,
    http.BaseRequest request,
  ) {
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
  }

  String? _findLocationHeader(Map<String, String> headers) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == 'location') {
        return entry.value;
      }
    }
    return null;
  }

  Uri _resolveRedirectUri(Uri currentUri, String location) {
    try {
      return currentUri.resolve(location.trim());
    } catch (_) {
      throw const SecurityNetworkException(
        'Pengalihan jaringan ditolak: lokasi tidak valid.',
      );
    }
  }

  ({String method, Map<String, String> headers, List<int> body})
      _prepareRedirect({
    required int statusCode,
    required Uri previousUri,
    required Uri nextUri,
    required String method,
    required Map<String, String> headers,
    required List<int> body,
  }) {
    var nextMethod = method;
    var nextBody = body;
    final nextHeaders = Map<String, String>.from(headers);

    if (statusCode == 303 ||
        ((statusCode == 301 || statusCode == 302) &&
            method.toUpperCase() == 'POST')) {
      nextMethod = 'GET';
      nextBody = const [];
      nextHeaders.removeWhere((k, _) {
        final lower = k.toLowerCase();
        return lower == 'content-length' || lower == 'content-type';
      });
    }

    final sameOrigin = previousUri.host.toLowerCase() ==
            nextUri.host.toLowerCase() &&
        previousUri.port == nextUri.port;
    if (!sameOrigin) {
      nextHeaders.removeWhere(
        (k, _) => _sensitiveHeaders.contains(k.toLowerCase()),
      );
    }

    return (method: nextMethod, headers: nextHeaders, body: nextBody);
  }

  Future<void> _safeDrain(Stream<List<int>> stream) async {
    try {
      await stream.drain<void>().timeout(drainTimeout);
    } catch (_) {
      // Bounded drain: ignore timeout/stream cleanup errors so draining
      // can never hang indefinitely.
    }
  }

  @override
  void close() {
    if (_ownsHttpClient) {
      _ownedHttpClient?.close(force: true);
    }
    super.close();
  }
}
