import 'dart:async';

import 'package:agrinova/data/datasources/planting_schedule_service.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/notification_scheduler.dart';

/// Repository untuk mengelola Jadwal Tanam
/// Mendukung arsitektur Offline-First (Hive) dan Cloud Sync (Supabase)
class CalendarRepository {
  final PlantingScheduleService _scheduleService;
  final NotificationScheduler _notificationScheduler;

  CalendarRepository({
    required PlantingScheduleService scheduleService,
    NotificationScheduler? notificationScheduler,
  })  : _scheduleService = scheduleService,
        _notificationScheduler =
            notificationScheduler ?? NotificationScheduler();

  /// Stream notifikasi perubahan jadwal (termasuk setelah sinkronisasi selesai).
  Stream<void> get onSchedulesChanged {
    try {
      return _scheduleService.onSchedulesChanged;
    } catch (_) {
      return const Stream<void>.empty();
    }
  }

  /// Batalkan sinkronisasi aktif agar tidak menulis ulang data/notifikasi setelah logout.
  void invalidateActiveSync() {
    try {
      _scheduleService.invalidateActiveSync();
    } catch (_) {}
  }

  int? _readSyncEpoch() {
    try {
      return _scheduleService.syncEpoch;
    } catch (_) {
      return null;
    }
  }

  bool _isServiceOnline() {
    try {
      return _scheduleService.isOnline;
    } catch (_) {
      return false;
    }
  }

  void _triggerBackgroundSyncIfOnline() {
    if (!_isServiceOnline()) return;
    unawaited(
      syncPendingSchedules().catchError((Object e) {
        AppLogger().debug(
          'Agrinova',
          'CalendarRepository: Background sync error - $e',
        );
        return 0;
      }),
    );
  }

  /// Fetch semua jadwal tanam aktif (offline-first dari Hive)
  Future<List<Map<String, dynamic>>> fetchSchedules() async {
    try {
      final schedules = await _scheduleService.fetchSchedules();
      AppLogger().debug(
          'Agrinova', 'CalendarRepository: Loaded ${schedules.length} schedules');
      return schedules;
    } catch (e) {
      AppLogger()
          .debug('Agrinova', 'CalendarRepository: Error fetching schedules - $e');
      rethrow;
    }
  }

  /// Tambah jadwal baru (local-first) dan rekonsiliasi pengingat
  Future<int> addSchedule({
    required String namaTanaman,
    required DateTime tanggalTanam,
    String? catatan,
  }) async {
    try {
      final id = await _scheduleService.addSchedule(
        namaTanaman: namaTanaman,
        tanggalTanam: tanggalTanam,
        catatan: catatan,
      );
      AppLogger()
          .debug('Agrinova', 'CalendarRepository: Added schedule with ID $id');
      await reconcileNotifications();
      _triggerBackgroundSyncIfOnline();
      return id;
    } catch (e) {
      AppLogger()
          .debug('Agrinova', 'CalendarRepository: Error adding schedule - $e');
      rethrow;
    }
  }

  /// Update jadwal yang sudah ada (local-first) dan rekonsiliasi pengingat
  Future<void> updateSchedule({
    required int id,
    required String namaTanaman,
    required DateTime tanggalTanam,
    String? catatan,
  }) async {
    try {
      await _scheduleService.updateSchedule(
        id: id,
        namaTanaman: namaTanaman,
        tanggalTanam: tanggalTanam,
        catatan: catatan,
      );
      AppLogger()
          .debug('Agrinova', 'CalendarRepository: Updated schedule $id');
      await reconcileNotifications(extraKnownIds: [id]);
      _triggerBackgroundSyncIfOnline();
    } catch (e) {
      AppLogger()
          .debug('Agrinova', 'CalendarRepository: Error updating schedule - $e');
      rethrow;
    }
  }

  /// Hapus jadwal (local-first / tombstone) dan rekonsiliasi pengingat
  Future<void> deleteSchedule(int id) async {
    try {
      await _scheduleService.deleteSchedule(id);
      AppLogger()
          .debug('Agrinova', 'CalendarRepository: Deleted schedule $id');
      await reconcileNotifications(extraKnownIds: [id]);
      _triggerBackgroundSyncIfOnline();
    } catch (e) {
      AppLogger()
          .debug('Agrinova', 'CalendarRepository: Error deleting schedule - $e');
      rethrow;
    }
  }

  /// Sinkronkan jadwal offline yang tertunda lalu rekonsiliasi pengingat
  Future<int> syncPendingSchedules() async {
    final syncFuture = _scheduleService.syncPendingSchedules();
    final epochForThisSync = _readSyncEpoch();
    final synced = await syncFuture;
    if (epochForThisSync != null && _readSyncEpoch() != epochForThisSync) {
      return synced;
    }
    await reconcileNotifications(expectedSyncEpoch: epochForThisSync);
    return synced;
  }

  /// Jumlah jadwal belum tersinkron milik akun aktif.
  int countUnsyncedSchedules({String? userId}) {
    try {
      return _scheduleService.countUnsyncedSchedules(userId: userId);
    } catch (_) {
      return 0;
    }
  }

  /// Hapus jadwal lokal milik akun aktif (saat logout manual) dan batalkan pengingat.
  Future<void> clearSchedulesForLogout({String? userId}) async {
    invalidateActiveSync();

    List<int> knownIds = const [];
    try {
      knownIds = _scheduleService.getKnownScheduleIds(userId: userId);
      final removed = await _scheduleService.clearSchedulesForUser(userId);
      knownIds = {...knownIds, ...removed}.toList();
    } catch (_) {}

    try {
      await _notificationScheduler.reconcileCalendarReminders(
        const [],
        knownScheduleIds: knownIds,
      );
    } catch (e) {
      AppLogger().warning(
        'CalendarRepository',
        'Gagal membatalkan pengingat kalender saat logout',
        e,
      );
    }
  }

  /// Rekonsiliasi pengingat kalender melalui jalur tunggal.
  Future<void> reconcileNotifications({
    Iterable<int> extraKnownIds = const [],
    int? expectedSyncEpoch,
  }) async {
    try {
      final epoch = expectedSyncEpoch ?? _readSyncEpoch();
      final activeSchedules = await _scheduleService.fetchSchedules();
      if (epoch != null && _readSyncEpoch() != epoch) {
        return;
      }
      List<int> knownIds = const [];
      try {
        knownIds = _scheduleService.getKnownScheduleIds();
      } catch (_) {}

      if (epoch != null && _readSyncEpoch() != epoch) {
        return;
      }

      await _notificationScheduler.reconcileCalendarReminders(
        activeSchedules,
        knownScheduleIds: {...knownIds, ...extraKnownIds},
      );
    } catch (e) {
      AppLogger().warning(
        'CalendarRepository',
        'Gagal rekonsiliasi pengingat kalender',
        e,
      );
    }
  }
}
