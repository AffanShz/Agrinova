import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:agrinova/data/repositories/calendar_repository.dart';
import 'package:agrinova/core/services/app_logger.dart';

part 'calendar_event.dart';
part 'calendar_state.dart';

/// BLoC untuk mengelola state halaman Kalender Tanam
class CalendarBloc extends Bloc<CalendarEvent, CalendarState> {
  final CalendarRepository _calendarRepository;
  StreamSubscription<void>? _schedulesChangedSub;
  DateTime? _lastSelectedDate;
  DateTime? _lastFocusedDate;

  CalendarBloc({
    required CalendarRepository calendarRepository,
  })  : _calendarRepository = calendarRepository,
        super(CalendarInitial()) {
    on<LoadSchedules>(_onLoadSchedules);
    on<RefreshSchedules>(_onRefreshSchedules);
    on<AddSchedule>(_onAddSchedule);
    on<UpdateSchedule>(_onUpdateSchedule);
    on<DeleteSchedule>(_onDeleteSchedule);

    on<SelectDate>(_onSelectDate);
    on<PageChanged>(_onPageChanged);

    _schedulesChangedSub = _calendarRepository.onSchedulesChanged.listen((_) {
      if (!isClosed) {
        add(RefreshSchedules());
      }
    });
  }

  DateTime _resolveSelectedDate(CalendarState currentState) {
    if (currentState is CalendarLoaded) return currentState.selectedDate;
    if (currentState is CalendarScheduleAdded) return currentState.selectedDate;
    if (currentState is CalendarScheduleUpdated) {
      return currentState.selectedDate;
    }
    return _lastSelectedDate ?? DateTime.now();
  }

  DateTime _resolveFocusedDate(CalendarState currentState) {
    if (currentState is CalendarLoaded) return currentState.focusedDate;
    if (currentState is CalendarScheduleAdded) return currentState.focusedDate;
    if (currentState is CalendarScheduleUpdated) {
      return currentState.focusedDate;
    }
    return _lastFocusedDate ?? DateTime.now();
  }

  /// Handle load schedules
  Future<void> _onLoadSchedules(
    LoadSchedules event,
    Emitter<CalendarState> emit,
  ) async {
    emit(CalendarLoading());

    try {
      final schedules = await _calendarRepository.fetchSchedules();
      final now = DateTime.now();
      final selectedDate = _lastSelectedDate ?? now;
      final focusedDate = _lastFocusedDate ?? now;
      _lastSelectedDate = selectedDate;
      _lastFocusedDate = focusedDate;

      emit(CalendarLoaded(
        schedules: schedules,
        selectedDate: selectedDate,
        focusedDate: focusedDate,
      ));
    } catch (e) {
      AppLogger().warning('CalendarBloc', 'Load schedules error', e);
      emit(const CalendarError(
          message: 'Gagal memuat jadwal tanam. Silakan coba lagi.'));
    }
  }

  /// Handle silent refresh setelah sinkronisasi selesai
  Future<void> _onRefreshSchedules(
    RefreshSchedules event,
    Emitter<CalendarState> emit,
  ) async {
    try {
      final schedules = await _calendarRepository.fetchSchedules();
      final currentState = state;
      final selectedDate = _resolveSelectedDate(currentState);
      final focusedDate = _resolveFocusedDate(currentState);
      _lastSelectedDate = selectedDate;
      _lastFocusedDate = focusedDate;

      emit(CalendarLoaded(
        schedules: schedules,
        selectedDate: selectedDate,
        focusedDate: focusedDate,
      ));
    } catch (e) {
      AppLogger().debug('Agrinova', 'CalendarBloc Refresh Error: $e');
    }
  }

  /// Handle add schedule
  Future<void> _onAddSchedule(
    AddSchedule event,
    Emitter<CalendarState> emit,
  ) async {
    try {
      // Get ID from repository
      final newId = await _calendarRepository.addSchedule(
        namaTanaman: event.namaTanaman,
        tanggalTanam: event.tanggalTanam,
        catatan: event.catatan,
      );

      // Reload schedules setelah add
      final schedules = await _calendarRepository.fetchSchedules();

      final currentState = state;
      final selectedDate = _resolveSelectedDate(currentState);
      final focusedDate = _resolveFocusedDate(currentState);
      _lastSelectedDate = selectedDate;
      _lastFocusedDate = focusedDate;

      // Emit CalendarScheduleAdded first for notification scheduling
      emit(CalendarScheduleAdded(
        newScheduleId: newId,
        namaTanaman: event.namaTanaman,
        tanggalTanam: event.tanggalTanam,
        schedules: schedules,
        selectedDate: selectedDate,
        focusedDate: focusedDate,
      ));

      // Then emit CalendarLoaded to restore normal state
      // This fixes the issue where calendar becomes stuck after adding
      await Future.delayed(const Duration(milliseconds: 100));
      emit(CalendarLoaded(
        schedules: schedules,
        selectedDate: selectedDate,
        focusedDate: focusedDate,
      ));
    } catch (e) {
      AppLogger().warning('CalendarBloc', 'Add schedule error', e);
      emit(const CalendarError(
          message: 'Gagal menambah jadwal. Silakan coba lagi.'));
    }
  }

  /// Handle update schedule
  Future<void> _onUpdateSchedule(
    UpdateSchedule event,
    Emitter<CalendarState> emit,
  ) async {
    try {
      await _calendarRepository.updateSchedule(
        id: event.id,
        namaTanaman: event.namaTanaman,
        tanggalTanam: event.tanggalTanam,
        catatan: event.catatan,
      );

      // Reload schedules setelah update
      final schedules = await _calendarRepository.fetchSchedules();

      final currentState = state;
      final selectedDate = _resolveSelectedDate(currentState);
      final focusedDate = _resolveFocusedDate(currentState);
      _lastSelectedDate = selectedDate;
      _lastFocusedDate = focusedDate;

      // Emit CalendarScheduleUpdated first for notification rescheduling
      emit(CalendarScheduleUpdated(
        scheduleId: event.id,
        namaTanaman: event.namaTanaman,
        tanggalTanam: event.tanggalTanam,
        schedules: schedules,
        selectedDate: selectedDate,
        focusedDate: focusedDate,
      ));

      // Then emit CalendarLoaded to restore normal state
      await Future.delayed(const Duration(milliseconds: 100));
      emit(CalendarLoaded(
        schedules: schedules,
        selectedDate: selectedDate,
        focusedDate: focusedDate,
      ));
    } catch (e) {
      AppLogger().warning('CalendarBloc', 'Update schedule error', e);
      emit(const CalendarError(
          message: 'Gagal memperbarui jadwal. Silakan coba lagi.'));
    }
  }

  /// Handle delete schedule
  Future<void> _onDeleteSchedule(
    DeleteSchedule event,
    Emitter<CalendarState> emit,
  ) async {
    try {
      await _calendarRepository.deleteSchedule(event.id);

      // Reload schedules setelah delete
      final schedules = await _calendarRepository.fetchSchedules();

      final currentState = state;
      final selectedDate = _resolveSelectedDate(currentState);
      final focusedDate = _resolveFocusedDate(currentState);
      _lastSelectedDate = selectedDate;
      _lastFocusedDate = focusedDate;

      emit(CalendarLoaded(
        schedules: schedules,
        selectedDate: selectedDate,
        focusedDate: focusedDate,
      ));
    } catch (e) {
      AppLogger().warning('CalendarBloc', 'Delete schedule error', e);
      emit(const CalendarError(
          message: 'Gagal menghapus jadwal. Silakan coba lagi.'));
    }
  }

  /// Handle select date
  void _onSelectDate(
    SelectDate event,
    Emitter<CalendarState> emit,
  ) {
    _lastSelectedDate = event.date;
    _lastFocusedDate = event.date;
    final currentState = state;
    if (currentState is CalendarLoaded) {
      emit(currentState.copyWith(
        selectedDate: event.date,
        focusedDate: event.date,
      ));
    }
  }

  /// Handle page changed (month swiping)
  void _onPageChanged(
    PageChanged event,
    Emitter<CalendarState> emit,
  ) {
    _lastFocusedDate = event.focusedDay;
    final currentState = state;
    if (currentState is CalendarLoaded) {
      emit(currentState.copyWith(
        focusedDate: event.focusedDay,
      ));
    }
  }

  @override
  Future<void> close() {
    _schedulesChangedSub?.cancel();
    return super.close();
  }
}
