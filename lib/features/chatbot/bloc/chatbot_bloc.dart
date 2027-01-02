import 'dart:io';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:agrinova/data/models/chat_message.dart';
import 'package:agrinova/data/models/chat_session.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/data/repositories/chatbot_repository.dart';
import 'package:agrinova/core/services/app_logger.dart';

part 'chatbot_event.dart';
part 'chatbot_state.dart';

class ChatbotBloc extends Bloc<ChatbotEvent, ChatbotState> {
  final ChatbotRepository _chatbotRepository;
  final CacheService _cacheService;

  ChatbotBloc({
    required ChatbotRepository chatbotRepository,
    CacheService? cacheService,
  })  : _chatbotRepository = chatbotRepository,
        _cacheService = cacheService ?? CacheService(),
        super(const ChatbotInitial()) {
    on<InitChatbot>(_onInitChatbot);
    on<SendMessage>(_onSendMessage);
    on<LoadChatSession>(_onLoadChatSession);
    on<StartNewChat>(_onStartNewChat);
    on<DeleteChatSession>(_onDeleteChatSession);
    on<ClearAllChatHistory>(_onClearAllChatHistory);
    on<ResetChat>(_onResetChat);

    add(const InitChatbot());
  }

  void _onInitChatbot(InitChatbot event, Emitter<ChatbotState> emit) {
    final sessions = _chatbotRepository.getChatSessions();
    final targetId = event.sessionId ?? _chatbotRepository.getLastActiveSessionId();

    if (targetId != null) {
      final session = _chatbotRepository.getChatSession(targetId);
      if (session != null && session.messages.isNotEmpty) {
        _chatbotRepository.loadSessionHistory(session.messages);
        emit(ChatbotLoaded(
          sessionId: session.id,
          messages: List.from(session.messages),
          isStreaming: false,
          sessions: sessions,
        ));
        return;
      }
    }

    emit(ChatbotInitial(sessions: sessions));
  }

  String _generateSessionTitle(String text, String? imagePath) {
    if (text.trim().isNotEmpty) {
      final clean = text.trim();
      return clean.length > 35 ? '${clean.substring(0, 32)}...' : clean;
    }
    if (imagePath != null) {
      return 'Analisis Gambar Tanaman';
    }
    return 'Konsultasi Pertanian';
  }

  String? _extractSessionId(ChatbotState currentState) {
    if (currentState is ChatbotLoaded) return currentState.sessionId;
    if (currentState is ChatbotError) return currentState.sessionId;
    if (currentState is ChatbotQuotaExceeded) return currentState.sessionId;
    return null;
  }

  List<ChatMessage> _extractMessages(ChatbotState currentState) {
    if (currentState is ChatbotLoaded) {
      return List<ChatMessage>.from(currentState.messages);
    }
    if (currentState is ChatbotError) {
      return List<ChatMessage>.from(currentState.messages);
    }
    if (currentState is ChatbotQuotaExceeded) {
      return List<ChatMessage>.from(currentState.messages);
    }
    return <ChatMessage>[];
  }

  Future<void> _onSendMessage(
    SendMessage event,
    Emitter<ChatbotState> emit,
  ) async {
    final sessions = _chatbotRepository.getChatSessions();

    // Validasi file gambar jika ada
    if (event.imagePath != null && event.imagePath!.isNotEmpty) {
      final validationError = _chatbotRepository.validateImageFile(File(event.imagePath!));
      if (validationError != null) {
        emit(ChatbotError(
          sessionId: _extractSessionId(state),
          messages: _extractMessages(state),
          error: validationError,
          sessions: sessions,
        ));
        return;
      }
    }

    final sanitized = _chatbotRepository.sanitizeInput(event.text);
    final hasImage = event.imagePath != null && event.imagePath!.isNotEmpty;

    if (sanitized.isEmpty && !hasImage) {
      final existingSessionId = _extractSessionId(state);
      emit(ChatbotLoaded(
        sessionId: (existingSessionId != null && existingSessionId.isNotEmpty)
            ? existingSessionId
            : 'session_${DateTime.now().millisecondsSinceEpoch}',
        messages: _extractMessages(state),
        isStreaming: false,
        sessions: sessions,
      ));
      return;
    }

    // Kuota chat akun gratis dijaga di sini, bukan di UI, supaya semua jalur
    // masuk ikut terhitung: input bar, tombol saran, hasil scan, dan riwayat
    // scan. Diletakkan setelah pemeriksaan pesan kosong karena pesan kosong
    // tidak menghasilkan jawaban, jadi tidak boleh memotong kuota.
    var quotaCharged = false;
    var imageQuotaCharged = false;
    if (!_cacheService.isPremiumActive()) {
      final subDetails = _cacheService.getSubscriptionDetails();
      final remaining = subDetails['remainingFreeChats'] as int? ?? 0;
      final remainingImages = subDetails['remainingFreeImages'] as int? ?? 0;
      
      if (hasImage && remainingImages <= 0) {
        emit(ChatbotQuotaExceeded(
          sessionId: _extractSessionId(state),
          messages: _extractMessages(state),
          sessions: sessions,
          reason: 'image',
        ));
        return;
      }
      
      if (remaining <= 0) {
        emit(ChatbotQuotaExceeded(
          sessionId: _extractSessionId(state),
          messages: _extractMessages(state),
          sessions: sessions,
          reason: 'chat',
        ));
        return;
      }
      await _cacheService.incrementFreeChatCount();
      quotaCharged = true;
      if (hasImage) {
        await _cacheService.incrementFreeImageCount();
        imageQuotaCharged = true;
      }
    }

    final existingSessionId = _extractSessionId(state);
    final sessionId = (existingSessionId != null && existingSessionId.isNotEmpty)
        ? existingSessionId
        : 'session_${DateTime.now().millisecondsSinceEpoch}';

    final currentMessages = _extractMessages(state);

    final userMessage = ChatMessage(
      id: 'msg_${DateTime.now().millisecondsSinceEpoch}',
      role: MessageRole.user,
      content: sanitized,
      imagePath: event.imagePath,
      timestamp: DateTime.now(),
    );

    currentMessages.add(userMessage);

    emit(ChatbotLoaded(
      sessionId: sessionId,
      messages: List.from(currentMessages),
      isStreaming: true,
      sessions: sessions,
    ));

    final botTimestamp = DateTime.now();
    final botMessage = ChatMessage(
      id: 'msg_${botTimestamp.millisecondsSinceEpoch}',
      role: MessageRole.bot,
      content: '',
      timestamp: botTimestamp,
      isStreaming: true,
    );

    currentMessages.add(botMessage);
    final botIndex = currentMessages.length - 1;

    emit(ChatbotLoaded(
      sessionId: sessionId,
      messages: List.from(currentMessages),
      isStreaming: true,
      sessions: sessions,
    ));

    String accumulatedText = '';

    try {
      final stream = _chatbotRepository.sendMessage(
        userText: sanitized,
        imagePath: event.imagePath,
        currentWeather: event.currentWeather,
        plantingSchedules: event.plantingSchedules,
        recentScanHistory: event.recentScanHistory,
      );

      await for (final token in stream) {
        if (isClosed) return;
        accumulatedText += token;
        currentMessages[botIndex] = ChatMessage(
          id: botMessage.id,
          role: MessageRole.bot,
          content: accumulatedText,
          timestamp: botTimestamp,
          isStreaming: true,
        );
        emit(ChatbotLoaded(
          sessionId: sessionId,
          messages: List.from(currentMessages),
          isStreaming: true,
          sessions: sessions,
        ));
      }

      if (isClosed) return;
      currentMessages[botIndex] = ChatMessage(
        id: botMessage.id,
        role: MessageRole.bot,
        content: accumulatedText,
        timestamp: botTimestamp,
        isStreaming: false,
      );

      // Simpan percakapan ke Hive
      final existingSession = _chatbotRepository.getChatSession(sessionId);
      final sessionTitle = existingSession?.title ??
          _generateSessionTitle(sanitized, event.imagePath);

      final updatedSession = ChatSession(
        id: sessionId,
        title: sessionTitle,
        createdAt: existingSession?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
        messages: List.from(currentMessages),
      );

      await _chatbotRepository.saveChatSession(updatedSession);
      await _chatbotRepository.setLastActiveSessionId(sessionId);

      final updatedSessions = _chatbotRepository.getChatSessions();

      emit(ChatbotLoaded(
        sessionId: sessionId,
        messages: List.from(currentMessages),
        isStreaming: false,
        sessions: updatedSessions,
      ));
    } catch (e) {
      // Kuota hanya dipotong untuk jawaban yang benar-benar diterima user.
      // Kalau gagal sebelum satu token pun sampai, kembalikan kuotanya.
      if (quotaCharged && accumulatedText.isEmpty) {
        await _cacheService.refundFreeChatCount();
      }
      if (imageQuotaCharged && accumulatedText.isEmpty) {
        await _cacheService.refundFreeImageCount();
      }

      if (isClosed) return;
      AppLogger().warning('ChatbotBloc', 'Failed to send chat message', e);
      currentMessages[botIndex] = ChatMessage(
        id: botMessage.id,
        role: MessageRole.bot,
        content: accumulatedText.isNotEmpty
            ? accumulatedText
            : 'Maaf, terjadi kesalahan saat menghubungi asisten AI. Silakan periksa koneksi atau coba lagi.',
        timestamp: botTimestamp,
        isStreaming: false,
      );

      // Simpan session yang sudah ada meskipun ada error parsial
      try {
        final existingSession = _chatbotRepository.getChatSession(sessionId);
        final sessionTitle = existingSession?.title ??
            _generateSessionTitle(sanitized, event.imagePath);
        final updatedSession = ChatSession(
          id: sessionId,
          title: sessionTitle,
          createdAt: existingSession?.createdAt ?? DateTime.now(),
          updatedAt: DateTime.now(),
          messages: List.from(currentMessages),
        );
        await _chatbotRepository.saveChatSession(updatedSession);
      } catch (_) {}

      final updatedSessions = _chatbotRepository.getChatSessions();

      final safeError = e is FormatException
          ? e.message
          : e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');

      emit(ChatbotError(
        sessionId: sessionId,
        messages: List.from(currentMessages),
        error: safeError,
        sessions: updatedSessions,
      ));
    }
  }

  void _onLoadChatSession(LoadChatSession event, Emitter<ChatbotState> emit) {
    final sessions = _chatbotRepository.getChatSessions();
    final session = _chatbotRepository.getChatSession(event.sessionId);

    if (session != null) {
      _chatbotRepository.loadSessionHistory(session.messages);
      _chatbotRepository.setLastActiveSessionId(session.id);
      emit(ChatbotLoaded(
        sessionId: session.id,
        messages: List.from(session.messages),
        isStreaming: false,
        sessions: sessions,
      ));
    }
  }

  void _onStartNewChat(StartNewChat event, Emitter<ChatbotState> emit) {
    _chatbotRepository.resetSession();
    _chatbotRepository.setLastActiveSessionId(null);
    final sessions = _chatbotRepository.getChatSessions();
    emit(ChatbotInitial(sessions: sessions));
  }

  Future<void> _onDeleteChatSession(
    DeleteChatSession event,
    Emitter<ChatbotState> emit,
  ) async {
    await _chatbotRepository.deleteChatSession(event.sessionId);
    final sessions = _chatbotRepository.getChatSessions();

    final currentSessionId = state is ChatbotLoaded
        ? (state as ChatbotLoaded).sessionId
        : state is ChatbotError
            ? (state as ChatbotError).sessionId
            : null;

    if (currentSessionId == event.sessionId) {
      _chatbotRepository.resetSession();
      await _chatbotRepository.setLastActiveSessionId(null);
      emit(ChatbotInitial(sessions: sessions));
    } else {
      if (state is ChatbotLoaded) {
        final current = state as ChatbotLoaded;
        emit(current.copyWith(sessions: sessions));
      } else if (state is ChatbotInitial) {
        emit(ChatbotInitial(sessions: sessions));
      }
    }
  }

  Future<void> _onClearAllChatHistory(
    ClearAllChatHistory event,
    Emitter<ChatbotState> emit,
  ) async {
    await _chatbotRepository.clearAllChatSessions();
    _chatbotRepository.resetSession();
    await _chatbotRepository.setLastActiveSessionId(null);
    emit(const ChatbotInitial(sessions: []));
  }

  void _onResetChat(ResetChat event, Emitter<ChatbotState> emit) {
    add(const StartNewChat());
  }
}
