import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../data/repositories/history_repository.dart';
import 'history_event.dart';
import 'history_state.dart';
import 'package:agrinova/core/services/app_logger.dart';

class HistoryBloc extends Bloc<HistoryEvent, HistoryState> {
  final HistoryRepository _historyRepository;

  HistoryBloc({required HistoryRepository historyRepository})
      : _historyRepository = historyRepository,
        super(const HistoryInitial()) {
    on<LoadHistory>(_onLoadHistory);
    on<DeleteHistoryItem>(_onDeleteHistoryItem);
    on<DeleteAllHistory>(_onDeleteAllHistory);
  }

  Future<void> _onLoadHistory(
      LoadHistory event, Emitter<HistoryState> emit) async {
    emit(const HistoryLoading());
    try {
      final items = await _historyRepository.getHistory();
      emit(HistoryLoaded(items));
    } catch (e) {
      AppLogger().debug('Agrinova', 'HistoryBloc Error: $e');
      emit(const HistoryError('Gagal memuat riwayat. Periksa koneksi internet.'));
    }
  }

  Future<void> _onDeleteHistoryItem(
      DeleteHistoryItem event, Emitter<HistoryState> emit) async {
    try {
      await _historyRepository.deleteHistoryItem(event.id);
      // Filter in-memory instead of re-fetching to avoid network round-trip
      if (state is HistoryLoaded) {
        final updated = (state as HistoryLoaded)
            .items
            .where((i) => i.id != event.id)
            .toList();
        emit(HistoryLoaded(updated));
      }
    } catch (e) {
      AppLogger().debug('Agrinova', 'HistoryBloc Delete Error: $e');
      emit(const HistoryError('Gagal menghapus riwayat.'));
    }
  }

  Future<void> _onDeleteAllHistory(
      DeleteAllHistory event, Emitter<HistoryState> emit) async {
    try {
      await _historyRepository.deleteAllHistory();
      emit(const HistoryLoaded([]));
    } catch (e) {
      AppLogger().debug('Agrinova', 'HistoryBloc DeleteAll Error: $e');
      emit(const HistoryError('Gagal menghapus semua riwayat.'));
    }
  }
}
