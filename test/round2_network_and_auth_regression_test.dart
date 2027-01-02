import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'package:agrinova/core/services/secure_http_client.dart';
import 'package:agrinova/data/repositories/auth_repository.dart';
import 'package:agrinova/features/auth/bloc/auth_bloc.dart';

/// Helper to create a valid-looking Supabase Auth session JSON payload.
Map<String, dynamic> _supabaseSessionJson({
  required String userId,
  required String email,
}) {
  // Minimal unsigned JWT structure (header.payload.sig) accepted by gotrue.
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}'));
  final exp = DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000;
  final payload = base64Url.encode(utf8.encode(jsonEncode({
    'sub': userId,
    'email': email,
    'aud': 'authenticated',
    'role': 'authenticated',
    'exp': exp,
  })));
  final fakeJwt = '$header.$payload.signature';

  return {
    'access_token': fakeJwt,
    'token_type': 'bearer',
    'expires_in': 3600,
    'refresh_token': 'refresh-token-$userId',
    'user': {
      'id': userId,
      'aud': 'authenticated',
      'role': 'authenticated',
      'email': email,
      'app_metadata': <String, dynamic>{},
      'user_metadata': <String, dynamic>{},
      'created_at': '2026-01-01T00:00:00Z',
    },
  };
}

class _ThrowingClient extends http.BaseClient {
  final Object errorToThrow;
  _ThrowingClient(this.errorToThrow);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw errorToThrow;
  }
}

class _CallbackClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;
  _CallbackClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handler(request);
}

void main() {
  late Directory certDir;
  late SecurityContext serverSecurityContext;

  setUpAll(() async {
    certDir = await Directory.systemTemp.createTemp('agrinova_tls_test_');
    final sep = Platform.pathSeparator;
    final configPath = '${certDir.path}${sep}openssl.cnf';
    final keyPath = '${certDir.path}${sep}key.pem';
    final certPath = '${certDir.path}${sep}cert.pem';

    await File(configPath).writeAsString('''
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = 127.0.0.1

[v3_req]
subjectAltName = IP:127.0.0.1, DNS:localhost
''');

    final result = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-keyout',
      keyPath,
      '-out',
      certPath,
      '-days',
      '1',
      '-nodes',
      '-config',
      configPath,
      '-extensions',
      'v3_req',
    ]);
    if (result.exitCode != 0) {
      fail('Failed to generate ephemeral TLS cert with openssl: ${result.stderr}');
    }

    serverSecurityContext = SecurityContext()
      ..useCertificateChain(certPath)
      ..usePrivateKey(keyPath);
  });

  tearDownAll(() async {
    if (await certDir.exists()) {
      await certDir.delete(recursive: true);
    }
  });

  HttpClient createLocalhostIoClient() {
    return HttpClient()
      ..badCertificateCallback = (cert, host, port) =>
          host == '127.0.0.1' || host == 'localhost';
  }

  group('Round-2 Regression Tests (local HTTPS server)', () {
    test(
      '1. Slow login A times out, then login B succeeds; even after A server handler finishes, currentUser remains B',
      () async {
        final serverAFinished = Completer<void>();
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverSecurityContext,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          final bodyStr = await utf8.decoder.bind(req).join();
          final body = jsonDecode(bodyStr) as Map<String, dynamic>;
          final email = body['email'] as String? ?? '';

          if (email == 'a@agrinova.id') {
            // Simulate slow login A that arrives after authSessionTimeout (120ms)
            await Future<void>.delayed(const Duration(milliseconds: 300));
            try {
              req.response.statusCode = HttpStatus.ok;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode(
                _supabaseSessionJson(userId: 'user-a', email: 'a@agrinova.id'),
              ));
              await req.response.close();
            } catch (_) {
              // Expected: client already aborted/closed the socket
            } finally {
              if (!serverAFinished.isCompleted) {
                serverAFinished.complete();
              }
            }
          } else if (email == 'b@agrinova.id') {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(
              _supabaseSessionJson(userId: 'user-b', email: 'b@agrinova.id'),
            ));
            await req.response.close();
          } else {
            req.response.statusCode = HttpStatus.badRequest;
            await req.response.close();
          }
        });

        final ioClient = createLocalhostIoClient();
        addTearDown(() => ioClient.close(force: true));

        final secureClient = SecureHttpClient(
          httpClient: ioClient,
          connectTimeout: const Duration(seconds: 2),
          requestTimeout: const Duration(seconds: 5),
          responseBodyIdleTimeout: const Duration(seconds: 5),
          authSessionTimeout: const Duration(milliseconds: 120),
        );
        addTearDown(secureClient.close);

        final supabase = sb.SupabaseClient(
          'https://127.0.0.1:${server.port}',
          'test-anon-key',
          httpClient: secureClient,
          authOptions: const sb.AuthClientOptions(autoRefreshToken: false),
        );
        addTearDown(supabase.dispose);

        final repo = AuthRepository(
          client: supabase,
          timeout: const Duration(milliseconds: 400),
        );
        final bloc = AuthBloc(
          authRepository: repo,
          onRestoreSubscription: () async {},
          onClearCache: () async {},
        );
        addTearDown(bloc.close);

        final states = <AuthState>[];
        final sub = bloc.stream.listen(states.add);
        addTearDown(sub.cancel);

        // Attempt login A -> should time out at ~120ms and abort connection
        bloc.add(const AuthSignInRequested(
          email: 'a@agrinova.id',
          password: 'passwordA',
        ));
        await Future<void>.delayed(const Duration(milliseconds: 220));

        expect(states.length, 2);
        expect(states[0], isA<AuthLoading>());
        expect(states[1], isA<AuthFailure>());
        expect(
          (states[1] as AuthFailure).message,
          equals('Koneksi lambat atau terputus. Coba lagi.'),
        );
        expect(supabase.auth.currentUser, isNull);

        // Immediately login as B -> succeeds
        bloc.add(const AuthSignInRequested(
          email: 'b@agrinova.id',
          password: 'passwordB',
        ));
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(states.last, isA<AuthSuccess>());
        expect(supabase.auth.currentUser?.email, equals('b@agrinova.id'));

        // Wait for A's slow server handler to finish + extra settle time
        await serverAFinished.future.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 80));

        // Account A MUST NOT overwrite Account B's session
        expect(supabase.auth.currentUser?.email, equals('b@agrinova.id'));
        expect(supabase.auth.currentUser?.id, equals('user-b'));
      },
    );

    test(
      '2. Login times out and user opens/switches to Sign Up; user is never auto-signed-in afterward',
      () async {
        final serverLoginFinished = Completer<void>();
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverSecurityContext,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          await utf8.decoder.bind(req).join();
          if (req.uri.path.endsWith('/auth/v1/token') &&
              req.uri.queryParameters['grant_type'] == 'password') {
            await Future<void>.delayed(const Duration(milliseconds: 280));
            try {
              req.response.statusCode = HttpStatus.ok;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode(
                _supabaseSessionJson(
                  userId: 'user-late',
                  email: 'late@agrinova.id',
                ),
              ));
              await req.response.close();
            } catch (_) {
              // Expected: client aborted the connection on timeout
            } finally {
              if (!serverLoginFinished.isCompleted) {
                serverLoginFinished.complete();
              }
            }
          } else {
            req.response.statusCode = HttpStatus.ok;
            await req.response.close();
          }
        });

        final ioClient = createLocalhostIoClient();
        addTearDown(() => ioClient.close(force: true));

        final secureClient = SecureHttpClient(
          httpClient: ioClient,
          connectTimeout: const Duration(seconds: 2),
          requestTimeout: const Duration(seconds: 5),
          responseBodyIdleTimeout: const Duration(seconds: 5),
          authSessionTimeout: const Duration(milliseconds: 100),
        );
        addTearDown(secureClient.close);

        final supabase = sb.SupabaseClient(
          'https://127.0.0.1:${server.port}',
          'test-anon-key',
          httpClient: secureClient,
          authOptions: const sb.AuthClientOptions(autoRefreshToken: false),
        );
        addTearDown(supabase.dispose);

        final repo = AuthRepository(
          client: supabase,
          timeout: const Duration(milliseconds: 400),
        );

        final authEvents = <sb.AuthChangeEvent>[];
        final authSub = supabase.auth.onAuthStateChange.listen((e) {
          authEvents.add(e.event);
        });
        addTearDown(authSub.cancel);

        // User starts on Login screen
        final loginBloc = AuthBloc(
          authRepository: repo,
          onRestoreSubscription: () async {},
          onClearCache: () async {},
        );
        final loginStates = <AuthState>[];
        final loginSub = loginBloc.stream.listen(loginStates.add);
        addTearDown(loginSub.cancel);

        loginBloc.add(const AuthSignInRequested(
          email: 'late@agrinova.id',
          password: 'secret',
        ));
        await Future<void>.delayed(const Duration(milliseconds: 180));

        expect(loginStates.last, isA<AuthFailure>());
        expect(
          (loginStates.last as AuthFailure).message,
          equals('Koneksi lambat atau terputus. Coba lagi.'),
        );

        // User switches to Sign Up screen (login bloc closed, new sign-up bloc opened)
        await loginBloc.close();
        final signUpBloc = AuthBloc(
          authRepository: repo,
          onRestoreSubscription: () async {},
          onClearCache: () async {},
        );
        addTearDown(signUpBloc.close);
        final signUpStates = <AuthState>[];
        final signUpSub = signUpBloc.stream.listen(signUpStates.add);
        addTearDown(signUpSub.cancel);

        // Wait for the late server handler to finish + settle time
        await serverLoginFinished.future.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 80));

        expect(supabase.auth.currentUser, isNull);
        expect(authEvents, isNot(contains(sb.AuthChangeEvent.signedIn)));
        expect(loginStates.whereType<AuthSuccess>(), isEmpty);
        expect(signUpStates.whereType<AuthSuccess>(), isEmpty);
      },
    );

    test(
      'Auth session total deadline applies to /auth/v1/signup body trickle, but NOT to grant_type=refresh_token',
      () async {
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverSecurityContext,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          await utf8.decoder.bind(req).join();
          if (req.uri.path == '/auth/v1/token' &&
              req.uri.queryParameters['grant_type'] == 'refresh_token') {
            // Takes 220ms (> authSessionTimeout 100ms), must NOT be cut off!
            await Future<void>.delayed(const Duration(milliseconds: 220));
            req.response.statusCode = HttpStatus.ok;
            req.response.write('{"refreshed":true}');
            await req.response.close();
          } else if (req.uri.path == '/auth/v1/signup') {
            // Sends headers immediately, then trickles chunks past 100ms total deadline
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentType = ContentType.json;
            req.response.write('{"part":1');
            await req.response.flush();
            for (var i = 0; i < 6; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 40));
              try {
                req.response.write(',"p$i":$i');
                await req.response.flush();
              } catch (_) {
                break;
              }
            }
            try {
              req.response.write('}');
              await req.response.close();
            } catch (_) {}
          } else {
            req.response.statusCode = HttpStatus.notFound;
            await req.response.close();
          }
        });

        final ioClient = createLocalhostIoClient();
        addTearDown(() => ioClient.close(force: true));

        final secureClient = SecureHttpClient(
          httpClient: ioClient,
          connectTimeout: const Duration(seconds: 2),
          requestTimeout: const Duration(seconds: 2),
          responseBodyIdleTimeout: const Duration(seconds: 2),
          authSessionTimeout: const Duration(milliseconds: 100),
        );
        addTearDown(secureClient.close);

        // Refresh token succeeds even though it takes longer than authSessionTimeout
        final refreshResp = await secureClient.post(
          Uri.parse(
            'https://127.0.0.1:${server.port}/auth/v1/token?grant_type=refresh_token',
          ),
          body: '{"refresh_token":"r1"}',
        );
        expect(refreshResp.statusCode, 200);
        expect(refreshResp.body, contains('refreshed'));

        // Signup times out at total deadline even though headers arrived immediately
        // and chunks keep arriving faster than responseBodyIdleTimeout
        await expectLater(
          secureClient.post(
            Uri.parse('https://127.0.0.1:${server.port}/auth/v1/signup'),
            body: '{"email":"test@agrinova.id","password":"secret"}',
          ),
          throwsA(isA<TimeoutException>()),
        );
      },
    );

    test(
      '3. Response body stalls after headers are sent -> times out and drops/aborts the connection',
      () async {
        final headersSent = Completer<void>();
        final serverWriteFailedOrClosed = Completer<bool>();

        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverSecurityContext,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.bufferOutput = false;
          req.response.write('partial-chunk-1');
          await req.response.flush();
          if (!headersSent.isCompleted) {
            headersSent.complete();
          }

          // Stall past responseBodyIdleTimeout (100ms), then verify socket was dropped
          await Future<void>.delayed(const Duration(milliseconds: 260));
          var dropped = false;
          try {
            // First write triggers TCP RST from peer if socket was closed;
            // subsequent write/flush observes EPIPE / connection reset.
            for (var i = 0; i < 5; i++) {
              req.response.write('after-stall-chunk-$i' * 64);
              await req.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            await req.response.close();
          } catch (_) {
            dropped = true;
          }
          if (!serverWriteFailedOrClosed.isCompleted) {
            serverWriteFailedOrClosed.complete(dropped);
          }
        });

        final ioClient = createLocalhostIoClient();
        addTearDown(() => ioClient.close(force: true));

        final secureClient = SecureHttpClient(
          httpClient: ioClient,
          connectTimeout: const Duration(seconds: 2),
          requestTimeout: const Duration(seconds: 5),
          responseBodyIdleTimeout: const Duration(milliseconds: 100),
        );
        addTearDown(secureClient.close);

        final stopwatch = Stopwatch()..start();
        await expectLater(
          secureClient.get(Uri.parse('https://127.0.0.1:${server.port}/stall')),
          throwsA(isA<TimeoutException>()),
        );
        stopwatch.stop();

        expect(headersSent.isCompleted, isTrue);
        // Should time out close to 100ms, well before the 5s requestTimeout
        expect(stopwatch.elapsedMilliseconds, lessThan(1000));

        final dropped = await serverWriteFailedOrClosed.future
            .timeout(const Duration(seconds: 2));
        expect(dropped, isTrue);
      },
    );

    test(
      '4. Active chat stream sending chunks longer than idle timeout total duration is NOT cut off when inter-chunk gaps stay within idle timeout',
      () async {
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverSecurityContext,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.bufferOutput = false;
          req.response.headers.set('content-type', 'text/event-stream');

          // 5 chunks spaced 60ms apart = ~300ms total > 150ms idle timeout
          for (var i = 1; i <= 5; i++) {
            req.response.write(
              'data: {"candidates":[{"content":{"parts":[{"text":"bagian-$i "}]}}]}\n\n',
            );
            await req.response.flush();
            if (i < 5) {
              await Future<void>.delayed(const Duration(milliseconds: 60));
            }
          }
          await req.response.close();
        });

        final ioClient = createLocalhostIoClient();
        addTearDown(() => ioClient.close(force: true));

        final secureClient = SecureHttpClient(
          httpClient: ioClient,
          connectTimeout: const Duration(seconds: 2),
          requestTimeout: const Duration(seconds: 5),
          responseBodyIdleTimeout: const Duration(milliseconds: 150),
        );
        addTearDown(secureClient.close);

        final stopwatch = Stopwatch()..start();
        final streamed = await secureClient.send(
          http.Request(
            'POST',
            Uri.parse('https://127.0.0.1:${server.port}/v1beta/stream'),
          ),
        );

        final received = await streamed.stream.transform(utf8.decoder).join();
        stopwatch.stop();

        // Total duration exceeded the 150ms idle timeout, yet stream succeeded
        expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(200));
        for (var i = 1; i <= 5; i++) {
          expect(received, contains('bagian-$i '));
        }
      },
    );

    test(
      'Downstream listener cancel aborts/closes underlying connection',
      () async {
        final serverDetectedCancel = Completer<bool>();
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverSecurityContext,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.bufferOutput = false;
          req.response.write('first-chunk');
          await req.response.flush();

          await Future<void>.delayed(const Duration(milliseconds: 150));
          var aborted = false;
          try {
            for (var i = 0; i < 5; i++) {
              req.response.write('second-chunk-$i' * 64);
              await req.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 20));
            }
            await req.response.close();
          } catch (_) {
            aborted = true;
          }
          if (!serverDetectedCancel.isCompleted) {
            serverDetectedCancel.complete(aborted);
          }
        });

        final ioClient = createLocalhostIoClient();
        addTearDown(() => ioClient.close(force: true));

        final secureClient = SecureHttpClient(
          httpClient: ioClient,
          responseBodyIdleTimeout: const Duration(seconds: 5),
        );
        addTearDown(secureClient.close);

        final streamed = await secureClient.send(
          http.Request(
            'GET',
            Uri.parse('https://127.0.0.1:${server.port}/cancel-me'),
          ),
        );

        final firstChunk = Completer<String>();
        late StreamSubscription<List<int>> sub;
        sub = streamed.stream.listen((chunk) {
          if (!firstChunk.isCompleted) {
            firstChunk.complete(utf8.decode(chunk));
          }
        });

        expect(await firstChunk.future, equals('first-chunk'));
        await sub.cancel();

        final aborted = await serverDetectedCancel.future
            .timeout(const Duration(seconds: 2));
        expect(aborted, isTrue);
      },
    );

    test(
      '_safeDrain cancels stalled redirect stream subscription on timeout',
      () async {
        var cancelled = false;
        final stalledController = StreamController<List<int>>(
          onCancel: () {
            cancelled = true;
          },
        );
        addTearDown(stalledController.close);

        final inner = _CallbackClient((req) async {
          if (req.url.path == '/redirect') {
            return http.StreamedResponse(
              stalledController.stream,
              302,
              headers: {'location': 'https://safe.example.com/final'},
            );
          }
          return http.StreamedResponse(Stream.value(utf8.encode('ok')), 200);
        });

        final client = SecureHttpClient(
          innerClient: inner,
          drainTimeout: const Duration(milliseconds: 40),
        );

        final resp = await client.get(
          Uri.parse('https://safe.example.com/redirect'),
        );
        expect(resp.statusCode, 200);
        expect(resp.body, 'ok');
        expect(cancelled, isTrue);
      },
    );

    test(
      'HttpException and TlsException are wrapped into http.ClientException without leaking URL',
      () async {
        const secretUrl =
            'https://secret-host.example.com/private?apikey=TOP_SECRET_KEY_999';

        final httpExClient = SecureHttpClient(
          innerClient: _ThrowingClient(
            HttpException('Invalid response', uri: Uri.parse(secretUrl)),
          ),
        );
        Object? caughtHttp;
        try {
          await httpExClient.get(Uri.parse(secretUrl));
        } catch (e) {
          caughtHttp = e;
        }
        expect(caughtHttp, isA<http.ClientException>());
        expect((caughtHttp as http.ClientException).uri, isNull);
        expect(caughtHttp.toString(), isNot(contains('TOP_SECRET_KEY_999')));
        expect(caughtHttp.toString(), isNot(contains('secret-host.example.com')));

        final tlsExClient = SecureHttpClient(
          innerClient: _ThrowingClient(
            const HandshakeException('Handshake error in client'),
          ),
        );
        Object? caughtTls;
        try {
          await tlsExClient.get(Uri.parse(secretUrl));
        } catch (e) {
          caughtTls = e;
        }
        expect(caughtTls, isA<http.ClientException>());
        expect((caughtTls as http.ClientException).uri, isNull);
        expect(caughtTls.toString(), isNot(contains('TOP_SECRET_KEY_999')));
        expect(caughtTls.toString(), isNot(contains('secret-host.example.com')));
      },
    );

    test(
      'Pausing response stream longer than responseBodyIdleTimeout does not trigger false timeout and completes on resume',
      () async {
        final allowSecondChunk = Completer<void>();
        final server = await HttpServer.bindSecure(
          InternetAddress.loopbackIPv4,
          0,
          serverSecurityContext,
        );
        addTearDown(() => server.close(force: true));

        server.listen((HttpRequest req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.bufferOutput = false;
          req.response.write('part-1');
          await req.response.flush();

          await allowSecondChunk.future;
          req.response.write('-part-2');
          await req.response.flush();
          await req.response.close();
        });

        final ioClient = createLocalhostIoClient();
        addTearDown(() => ioClient.close(force: true));

        final secureClient = SecureHttpClient(
          httpClient: ioClient,
          responseBodyIdleTimeout: const Duration(milliseconds: 80),
        );
        addTearDown(secureClient.close);

        final streamed = await secureClient.send(
          http.Request(
            'GET',
            Uri.parse('https://127.0.0.1:${server.port}/pausable-stream'),
          ),
        );

        final received = StringBuffer();
        final errors = <Object>[];
        final firstChunk = Completer<void>();
        final done = Completer<void>();

        late StreamSubscription<List<int>> sub;
        sub = streamed.stream.listen(
          (chunk) {
            received.write(utf8.decode(chunk));
            if (!firstChunk.isCompleted) {
              firstChunk.complete();
            }
          },
          onError: (Object error) {
            errors.add(error);
          },
          onDone: () {
            if (!done.isCompleted) {
              done.complete();
            }
          },
        );
        addTearDown(sub.cancel);

        await firstChunk.future.timeout(const Duration(seconds: 2));

        // Pause downstream listener for longer than responseBodyIdleTimeout (80ms)
        sub.pause();
        await Future<void>.delayed(const Duration(milliseconds: 180));
        expect(errors, isEmpty);

        // Resume and let server send the remaining chunk
        sub.resume();
        allowSecondChunk.complete();

        await done.future.timeout(const Duration(seconds: 2));
        expect(errors, isEmpty);
        expect(received.toString(), equals('part-1-part-2'));
      },
    );
  });
}
