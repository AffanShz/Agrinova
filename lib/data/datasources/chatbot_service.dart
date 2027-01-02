import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/secure_http_client.dart';
import 'package:agrinova/core/utils/security_validators.dart';
import 'package:agrinova/data/models/chat_message.dart';

class ChatbotService {
  static const Duration defaultSendTimeout = Duration(seconds: 45);
  static const Duration defaultStreamTimeout = Duration(seconds: 30);

  final String apiKey;
  final http.Client? _injectedClient;
  final Duration _sendTimeout;
  final Duration _streamTimeout;
  final Duration _retryDelay;
  final List<Map<String, dynamic>> _history = [];

  static const List<String> _candidateModels = [
    'gemini-3.6-flash',
    'gemini-3.5-flash',
    'gemini-3.5-flash-lite',
    'gemini-3.8-flash',
  ];

  static const String _apiBase =
      'https://generativelanguage.googleapis.com/v1beta';

  ChatbotService({
    required this.apiKey,
    http.Client? httpClient,
    Duration? sendTimeout,
    Duration? streamTimeout,
    Duration? retryDelay,
  })  : _injectedClient = httpClient,
        _sendTimeout = sendTimeout ?? defaultSendTimeout,
        _streamTimeout = streamTimeout ?? defaultStreamTimeout,
        _retryDelay = retryDelay ?? const Duration(milliseconds: 800);

  void initSession({required String systemPrompt}) {
    _history.clear();
    _history.add({
      'role': 'user',
      'parts': [
        {'text': systemPrompt}
      ]
    });
    _history.add({
      'role': 'model',
      'parts': [
        {
          'text':
              'Mengerti. Saya Asisten Tani, siap membantu seluruh pertanyaan dan analisis seputar pertanian dan perkebunan.'
        }
      ]
    });
  }

  void resetSession({required String systemPrompt}) {
    initSession(systemPrompt: systemPrompt);
  }

  void loadSessionHistory(List<ChatMessage> messages,
      {required String systemPrompt}) {
    initSession(systemPrompt: systemPrompt);
    for (final message in messages) {
      if (message.content.isEmpty) continue;
      _history.add({
        'role': message.role == MessageRole.user ? 'user' : 'model',
        'parts': [
          {'text': message.content}
        ]
      });
    }
  }

  static const int _maxHistoryTurns = 15; // user+model pairs

  Stream<String> sendMessageStream({
    required String prompt,
    File? imageFile,
  }) async* {
    final List<Map<String, dynamic>> userParts = [];

    final textPrompt = prompt.isNotEmpty
        ? prompt
        : (imageFile != null
            ? 'Tolong analisis gambar ini terkait pertanian atau perkebunan (nama tanaman, kondisi, hama/penyakit, atau rekomendasi perawatannya).'
            : 'Halo Asisten Tani.');

    userParts.add({'text': textPrompt});

    if (imageFile != null && await imageFile.exists()) {
      final length = await imageFile.length();
      SecurityValidators.validateImageFileSize(
        length,
        maxBytes: SecurityValidators.maxChatImageBytes,
      );
      final bytes = await imageFile.readAsBytes();
      final mimeType = SecurityValidators.validateImageBytes(
        bytes,
        maxBytes: SecurityValidators.maxChatImageBytes,
        allowHeic: true,
      );
      final base64Image = base64Encode(bytes);

      userParts.add({
        'inline_data': {
          'mime_type': mimeType,
          'data': base64Image,
        }
      });
    }

    final userTurn = <String, dynamic>{
      'role': 'user',
      'parts': userParts,
    };

    // Build request contents without mutating _history until a complete model
    // response succeeds, so failures/timeouts never leave dangling user turns.
    final requestContents = List<Map<String, dynamic>>.from(_history)
      ..add(userTurn);
    if (requestContents.length > 2 + _maxHistoryTurns * 2) {
      requestContents.removeRange(
        2,
        requestContents.length - _maxHistoryTurns * 2,
      );
    }

    String accumulatedText = '';
    var hadTimeout = false;
    var hadNetworkError = false;
    var hadQuotaError = false;
    var hadAuthError = false;
    var hadBusyError = false;

    // Rantai fallback model untuk mengatasi HTTP 503 / 429 (High Demand)
    for (final model in _candidateModels) {
      final url = Uri.parse(
        '$_apiBase/models/$model:streamGenerateContent?alt=sse',
      );
      final client = _injectedClient ??
          SecureHttpClient(
            requestTimeout: _sendTimeout,
          );

      try {
        final request = http.Request('POST', url)
          ..headers['Content-Type'] = 'application/json'
          ..headers['x-goog-api-key'] = apiKey
          ..body = json.encode({'contents': requestContents});

        final response = await client.send(request).timeout(_sendTimeout);

        if (response.statusCode != 200) {
          if (response.statusCode == 429) {
            hadQuotaError = true;
          } else if (response.statusCode == 401 || response.statusCode == 403) {
            hadAuthError = true;
          } else if (response.statusCode == 503) {
            hadBusyError = true;
          }
          try {
            await response.stream
                .drain<void>()
                .timeout(SecureHttpClient.defaultDrainTimeout);
          } catch (_) {}
          AppLogger().warning(
            'ChatbotService',
            'Model $model returned status ${response.statusCode}. Trying next fallback model...',
          );
          if (_retryDelay > Duration.zero) {
            await Future.delayed(_retryDelay);
          }
          continue;
        }

        await for (final line in response.stream
            .timeout(_streamTimeout)
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
          if (!line.startsWith('data: ')) continue;
          final data = line.substring(6).trim();
          if (data.isEmpty || data == '[DONE]') continue;

          try {
            final parsed = json.decode(data) as Map<String, dynamic>;
            final candidates = parsed['candidates'] as List?;
            if (candidates != null && candidates.isNotEmpty) {
              final parts = candidates[0]['content']?['parts'] as List?;
              if (parts != null && parts.isNotEmpty) {
                final text = parts[0]['text'] as String?;
                if (text != null && text.isNotEmpty) {
                  accumulatedText += text;
                  yield text;
                }
              }
            }
          } catch (e) {
            AppLogger().warning('ChatbotService', 'SSE parse error', e);
          }
        }

        if (accumulatedText.isNotEmpty) {
          _history.add(userTurn);
          _history.add({
            'role': 'model',
            'parts': [
              {'text': accumulatedText}
            ]
          });
          // Keep system seed (2 entries) + last N turns to avoid context overflow
          if (_history.length > 2 + _maxHistoryTurns * 2) {
            _history.removeRange(2, _history.length - _maxHistoryTurns * 2);
          }
          return;
        }
      } on TimeoutException catch (e) {
        hadTimeout = true;
        AppLogger().warning('ChatbotService', 'Timeout on model $model', e);
        if (accumulatedText.isNotEmpty) {
          throw TimeoutException(
            'Koneksi ke Asisten Tani terhenti (batas waktu habis). Silakan coba lagi.',
          );
        }
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      } on SocketException catch (e) {
        hadNetworkError = true;
        AppLogger().warning('ChatbotService', 'Network error on model $model', e);
        if (accumulatedText.isNotEmpty) {
          throw Exception(
            'Koneksi terputus saat menerima jawaban Asisten Tani. Silakan coba lagi.',
          );
        }
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      } on http.ClientException catch (e) {
        hadNetworkError = true;
        AppLogger().warning('ChatbotService', 'HTTP client error on model $model', e);
        if (accumulatedText.isNotEmpty) {
          throw Exception(
            'Koneksi terputus saat menerima jawaban Asisten Tani. Silakan coba lagi.',
          );
        }
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      } catch (e) {
        AppLogger().warning('ChatbotService', 'Request failed on model $model', e);
        if (accumulatedText.isNotEmpty) {
          throw Exception(
            'Terjadi gangguan saat menerima jawaban Asisten Tani. Silakan coba lagi.',
          );
        }
        if (_retryDelay > Duration.zero) {
          await Future.delayed(_retryDelay);
        }
      } finally {
        if (_injectedClient == null) {
          client.close();
        }
      }
    }

    if (accumulatedText.isEmpty) {
      if (hadTimeout) {
        throw TimeoutException(
          'Permintaan ke Asisten Tani melebihi batas waktu. Silakan coba lagi.',
        );
      }
      if (hadNetworkError) {
        throw Exception(
          'Tidak ada koneksi internet. Periksa jaringan Anda lalu coba lagi.',
        );
      }
      if (hadQuotaError) {
        throw Exception(
          'Terlalu banyak permintaan ke Asisten Tani (429). Silakan coba lagi nanti.',
        );
      }
      if (hadAuthError) {
        throw Exception(
          'API key tidak valid atau akses ditolak (403). Periksa konfigurasi aplikasi.',
        );
      }
      if (hadBusyError) {
        throw Exception(
          'Server Asisten Tani sedang sibuk (503). Silakan coba beberapa saat lagi.',
        );
      }
      throw Exception(
        'Server Asisten Tani sedang tidak dapat dijangkau. Silakan coba beberapa saat lagi.',
      );
    }
  }

  bool get isReady => _history.isNotEmpty;

  @visibleForTesting
  List<Map<String, dynamic>> get historyForTesting =>
      List.unmodifiable(_history);
}
