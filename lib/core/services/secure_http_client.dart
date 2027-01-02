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
/// `https` -> `http` redirects), connect/request/body-idle timeouts with
/// connection cancellation/abort on timeout or stream cancel, strict total
/// deadline for auth session creation endpoints, and bounded response draining.
class SecureHttpClient extends http.BaseClient {
  static const Duration defaultConnectTimeout = Duration(seconds: 15);
  static const Duration defaultRequestTimeout = Duration(seconds: 45);
  static const Duration defaultResponseBodyIdleTimeout = Duration(seconds: 45);
  static const Duration defaultAuthSessionTimeout = Duration(seconds: 18);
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
  final Duration responseBodyIdleTimeout;
  final Duration authSessionTimeout;
  final Duration drainTimeout;
  final int maxRedirects;
  final HttpClient? _customHttpClient;
  final http.Client? _innerClient;
  final bool _ownsHttpClient;
  HttpClient? _ownedHttpClient;

  SecureHttpClient({
    this.connectTimeout = defaultConnectTimeout,
    this.requestTimeout = defaultRequestTimeout,
    this.responseBodyIdleTimeout = defaultResponseBodyIdleTimeout,
    this.authSessionTimeout = defaultAuthSessionTimeout,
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

  /// Returns `true` for Supabase auth session-creating endpoints that require
  /// a strict total deadline (including full response body read):
  /// - `/auth/v1/token` with `grant_type=password`
  /// - `/auth/v1/signup`
  ///
  /// Explicitly excludes `grant_type=refresh_token` and other token grant types.
  static bool isAuthSessionCreationRequest(Uri uri) {
    var path = uri.path.toLowerCase();
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path == '/auth/v1/signup' || path.endsWith('/auth/v1/signup')) {
      return true;
    }
    if (path == '/auth/v1/token' || path.endsWith('/auth/v1/token')) {
      final grantType = uri.queryParameters['grant_type']?.toLowerCase();
      return grantType == 'password';
    }
    return false;
  }

  static Object _sanitizeTransportError(Object error) {
    if (error is HttpException) {
      return http.ClientException(
        'Koneksi HTTP terputus atau tidak valid.',
      );
    }
    if (error is TlsException) {
      return http.ClientException(
        'Koneksi aman (TLS/SSL) gagal.',
      );
    }
    if (error is http.ClientException && error.uri != null) {
      return http.ClientException(error.message);
    }
    return error;
  }

  Duration _effectiveTimeout(Duration base, DateTime? totalDeadlineAt) {
    if (totalDeadlineAt == null) return base;
    final remaining = totalDeadlineAt.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException(
        'Permintaan jaringan melebihi batas waktu.',
        authSessionTimeout,
      );
    }
    return remaining < base ? remaining : base;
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
    final isAuthSession = isAuthSessionCreationRequest(request.url);
    final totalDeadlineAt =
        isAuthSession ? DateTime.now().add(authSessionTimeout) : null;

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
      final effectiveRequestTimeout =
          _effectiveTimeout(requestTimeout, totalDeadlineAt);

      final outgoing = http.Request(currentMethod, currentUri)
        ..followRedirects = false
        ..persistentConnection = request.persistentConnection
        ..headers.addAll(currentHeaders);
      if (currentBody.isNotEmpty) {
        outgoing.bodyBytes = currentBody;
      }

      final http.StreamedResponse response;
      try {
        response = await _innerClient!.send(outgoing).timeout(
          effectiveRequestTimeout,
          onTimeout: () {
            throw TimeoutException(
              'Permintaan jaringan melebihi batas waktu.',
              isAuthSession ? authSessionTimeout : requestTimeout,
            );
          },
        );
      } on TimeoutException {
        rethrow;
      } on SecurityNetworkException {
        rethrow;
      } catch (e) {
        throw _sanitizeTransportError(e);
      }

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
          return _wrapInnerResponse(
            response,
            request,
            totalDeadlineAt: totalDeadlineAt,
          );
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

      return _wrapInnerResponse(
        response,
        request,
        totalDeadlineAt: totalDeadlineAt,
      );
    }
  }

  http.StreamedResponse _wrapInnerResponse(
    http.StreamedResponse response,
    http.BaseRequest request, {
    DateTime? totalDeadlineAt,
  }) {
    return http.StreamedResponse(
      _wrapResponseStream(
        response.stream,
        onAbort: () {},
        totalDeadlineAt: totalDeadlineAt,
      ),
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request ?? request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  Future<http.StreamedResponse> _sendViaIoClient(
    http.BaseRequest request,
  ) async {
    final isAuthSession = isAuthSessionCreationRequest(request.url);
    final totalDeadlineAt =
        isAuthSession ? DateTime.now().add(authSessionTimeout) : null;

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

      final effectiveRequestTimeout =
          _effectiveTimeout(requestTimeout, totalDeadlineAt);
      final effectiveConnectTimeout =
          _effectiveTimeout(connectTimeout, totalDeadlineAt);
      final reportedTimeout =
          isAuthSession ? authSessionTimeout : requestTimeout;

      HttpClientRequest? ioRequest;
      var timedOut = false;
      final deadlineTimer = Timer(effectiveRequestTimeout, () {
        timedOut = true;
        try {
          ioRequest?.abort(
            TimeoutException(
              'Permintaan jaringan melebihi batas waktu.',
              reportedTimeout,
            ),
          );
        } catch (_) {}
      });

      try {
        ioRequest = await _ioClient
            .openUrl(currentMethod, currentUri)
            .timeout(
          effectiveConnectTimeout,
          onTimeout: () {
            timedOut = true;
            throw TimeoutException(
              'Koneksi jaringan melebihi batas waktu.',
              effectiveConnectTimeout,
            );
          },
        );

        if (timedOut) {
          try {
            ioRequest.abort(
              TimeoutException(
                'Permintaan jaringan melebihi batas waktu.',
                reportedTimeout,
              ),
            );
          } catch (_) {}
          throw TimeoutException(
            'Permintaan jaringan melebihi batas waktu.',
            reportedTimeout,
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

        final closeTimeout = _effectiveTimeout(requestTimeout, totalDeadlineAt);
        final ioResponse = await ioRequest.close().timeout(
          closeTimeout,
          onTimeout: () {
            timedOut = true;
            try {
              ioRequest?.abort(
                TimeoutException(
                  'Permintaan jaringan melebihi batas waktu.',
                  reportedTimeout,
                ),
              );
            } catch (_) {}
            throw TimeoutException(
              'Permintaan jaringan melebihi batas waktu.',
              reportedTimeout,
            );
          },
        );

        deadlineTimer.cancel();

        final activeRequest = ioRequest;
        void abortRequest() {
          try {
            activeRequest.abort();
          } catch (_) {}
        }

        final location = ioResponse.headers.value(HttpHeaders.locationHeader);
        if (_redirectStatusCodes.contains(ioResponse.statusCode) &&
            location != null &&
            location.isNotEmpty) {
          final nextUri = _resolveRedirectUri(currentUri, location);

          if (!request.followRedirects) {
            if (nextUri.scheme.toLowerCase() != 'https' ||
                nextUri.host.isEmpty) {
              await _safeDrain(ioResponse, onAbort: abortRequest);
              validateHttpsUri(nextUri, isRedirect: true);
            }
            return _toStreamedResponse(
              ioResponse,
              request,
              onAbort: abortRequest,
              totalDeadlineAt: totalDeadlineAt,
            );
          }

          await _safeDrain(ioResponse, onAbort: abortRequest);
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

        return _toStreamedResponse(
          ioResponse,
          request,
          onAbort: abortRequest,
          totalDeadlineAt: totalDeadlineAt,
        );
      } on TimeoutException {
        try {
          ioRequest?.abort();
        } catch (_) {}
        rethrow;
      } on SecurityNetworkException {
        rethrow;
      } catch (e) {
        if (timedOut) {
          throw TimeoutException(
            'Permintaan jaringan melebihi batas waktu.',
            reportedTimeout,
          );
        }
        throw _sanitizeTransportError(e);
      } finally {
        deadlineTimer.cancel();
      }
    }
  }

  http.StreamedResponse _toStreamedResponse(
    HttpClientResponse ioResponse,
    http.BaseRequest request, {
    required void Function() onAbort,
    DateTime? totalDeadlineAt,
  }) {
    final headers = <String, String>{};
    ioResponse.headers.forEach((name, values) {
      headers[name] = values.join(',');
    });

    return http.StreamedResponse(
      _wrapResponseStream(
        ioResponse,
        onAbort: onAbort,
        totalDeadlineAt: totalDeadlineAt,
      ),
      ioResponse.statusCode,
      contentLength:
          ioResponse.contentLength == -1 ? null : ioResponse.contentLength,
      request: request,
      headers: headers,
      isRedirect: ioResponse.isRedirect,
      reasonPhrase: ioResponse.reasonPhrase,
    );
  }

  Stream<List<int>> _wrapResponseStream(
    Stream<List<int>> source, {
    required void Function() onAbort,
    DateTime? totalDeadlineAt,
  }) {
    late final StreamController<List<int>> controller;
    StreamSubscription<List<int>>? subscription;
    Timer? idleTimer;
    Timer? totalTimer;
    var sourceDone = false;
    var aborted = false;

    void cancelIdleTimer() {
      idleTimer?.cancel();
      idleTimer = null;
    }

    void cancelTimers() {
      cancelIdleTimer();
      totalTimer?.cancel();
      totalTimer = null;
    }

    void triggerAbort() {
      if (!aborted) {
        aborted = true;
        onAbort();
      }
    }

    void failWithTimeout(Duration duration) {
      cancelTimers();
      final cancelFuture = subscription?.cancel();
      subscription = null;
      if (cancelFuture != null) {
        unawaited(cancelFuture.catchError((_) {}));
      }
      triggerAbort();
      if (!controller.isClosed) {
        controller.addError(
          TimeoutException(
            'Permintaan jaringan melebihi batas waktu.',
            duration,
          ),
        );
        unawaited(controller.close());
      }
    }

    void resetIdleTimer() {
      idleTimer?.cancel();
      idleTimer = Timer(
        responseBodyIdleTimeout,
        () => failWithTimeout(responseBodyIdleTimeout),
      );
    }

    controller = StreamController<List<int>>(
      onListen: () {
        if (totalDeadlineAt != null) {
          final remaining = totalDeadlineAt.difference(DateTime.now());
          if (remaining <= Duration.zero) {
            failWithTimeout(authSessionTimeout);
            return;
          }
          totalTimer = Timer(
            remaining,
            () => failWithTimeout(authSessionTimeout),
          );
        }

        resetIdleTimer();
        subscription = source.listen(
          (chunk) {
            if (controller.isClosed) return;
            if (!controller.isPaused) {
              resetIdleTimer();
            }
            controller.add(chunk);
          },
          onError: (Object error, StackTrace stackTrace) {
            cancelTimers();
            sourceDone = true;
            if (!controller.isClosed) {
              controller.addError(_sanitizeTransportError(error), stackTrace);
              unawaited(controller.close());
            }
          },
          onDone: () {
            cancelTimers();
            sourceDone = true;
            if (!controller.isClosed) {
              unawaited(controller.close());
            }
          },
          cancelOnError: true,
        );
      },
      onPause: () {
        cancelIdleTimer();
        subscription?.pause();
      },
      onResume: () {
        subscription?.resume();
        if (!sourceDone && !controller.isClosed && !controller.isPaused) {
          resetIdleTimer();
        }
      },
      onCancel: () {
        cancelTimers();
        final cancelFuture = subscription?.cancel();
        subscription = null;
        if (!sourceDone) {
          triggerAbort();
        }
        if (cancelFuture != null) {
          return cancelFuture.catchError((_) {});
        }
        return null;
      },
    );

    return controller.stream;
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

  Future<void> _safeDrain(
    Stream<List<int>> stream, {
    void Function()? onAbort,
  }) async {
    final completer = Completer<void>();
    StreamSubscription<List<int>>? subscription;
    Timer? timer;

    void finish({required bool abort}) {
      timer?.cancel();
      timer = null;
      final cancelFuture = subscription?.cancel();
      subscription = null;
      if (abort) {
        onAbort?.call();
      }
      if (cancelFuture != null) {
        unawaited(cancelFuture.catchError((_) {}));
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    }

    try {
      timer = Timer(drainTimeout, () => finish(abort: true));
      subscription = stream.listen(
        (_) {},
        onError: (_, __) => finish(abort: true),
        onDone: () => finish(abort: false),
        cancelOnError: true,
      );
      await completer.future;
    } catch (_) {
      finish(abort: true);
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
