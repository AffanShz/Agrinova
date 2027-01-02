import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:agrinova/core/services/notification_scheduler.dart';
import 'package:agrinova/data/datasources/planting_schedule_service.dart';
import 'package:agrinova/data/models/notification_settings.dart';
import 'package:agrinova/data/repositories/calendar_repository.dart';

class _ServerPullFakeRemote implements PlantingScheduleRemoteDataSource {
  final List<Map<String, dynamic>> serverRows;
  int _nextId = 500;

  _ServerPullFakeRemote(this.serverRows);

  @override
  Future<List<Map<String, dynamic>>> fetchPage({
    required String userId,
    required int from,
    required int to,
  }) async {
    final userRows = serverRows
        .where((r) => r['user_id'] == userId)
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
    if (from >= userRows.length) return [];
    final end = (to + 1).clamp(0, userRows.length);
    return userRows.sublist(from, end);
  }

  @override
  Future<Map<String, dynamic>?> fetchByCloudId({
    required String userId,
    required int cloudId,
  }) async {
    for (final row in serverRows) {
      if (row['id'] == cloudId && row['user_id'] == userId) {
        return Map<String, dynamic>.from(row);
      }
    }
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>> findLegacyMatches({
    required String userId,
    required String plantName,
    required String plantingDate,
    required String? notes,
  }) async =>
      [];

  @override
  Future<Map<String, dynamic>> upsertModern(Map<String, dynamic> payload) async {
    final saved = {'id': _nextId++, ...payload};
    serverRows.add(saved);
    return Map<String, dynamic>.from(saved);
  }

  @override
  Future<Map<String, dynamic>> insertLegacy(Map<String, dynamic> payload) async =>
      upsertModern(payload);

  @override
  Future<Map<String, dynamic>> updateByCloudId({
    required String userId,
    required int cloudId,
    required Map<String, dynamic> payload,
  }) async {
    final idx = serverRows.indexWhere(
      (r) => r['id'] == cloudId && r['user_id'] == userId,
    );
    if (idx != -1) {
      serverRows[idx] = {...serverRows[idx], ...payload};
      return Map<String, dynamic>.from(serverRows[idx]);
    }
    return {'id': cloudId, ...payload};
  }

  @override
  Future<void> deleteByCloudId({
    required String userId,
    required int cloudId,
  }) async {
    serverRows.removeWhere((r) => r['id'] == cloudId && r['user_id'] == userId);
  }

  @override
  Future<void> deleteByClientId({
    required String userId,
    required String clientId,
  }) async {
    serverRows.removeWhere(
      (r) => r['client_id'] == clientId && r['user_id'] == userId,
    );
  }
}

void main() {
  group('NotificationScheduler.reconcileCalendarReminders Tests', () {
    late List<PendingNotificationInfo> pendingNotifications;
    late List<int> cancelledIds;
    late List<({int id, String title, String body, DateTime scheduledDate})>
        scheduled;
    late NotificationSettings settings;
    late DateTime fixedNow;

    List<int> pendingIds() => pendingNotifications.map((e) => e.id).toList();

    NotificationScheduler createScheduler() {
      return NotificationScheduler.forTesting(
        settingsProvider: () => settings,
        getPendingNotifications: () async =>
            List<PendingNotificationInfo>.from(pendingNotifications),
        scheduleNotification: ({
          required int id,
          required String title,
          required String body,
          required DateTime scheduledDate,
        }) async {
          scheduled.add((
            id: id,
            title: title,
            body: body,
            scheduledDate: scheduledDate,
          ));
          pendingNotifications.removeWhere((p) => p.id == id);
          pendingNotifications.add(
            PendingNotificationInfo(id: id, title: title, body: body),
          );
        },
        cancelNotification: (int id) async {
          cancelledIds.add(id);
          pendingNotifications.removeWhere((p) => p.id == id);
        },
        nowProvider: () => fixedNow,
      );
    }

    setUp(() {
      pendingNotifications = [];
      cancelledIds = [];
      scheduled = [];
      settings = const NotificationSettings(
        reminder1DayBefore: true,
        reminder1HourBefore: true,
        reminderAtTime: true,
      );
      fixedNow = DateTime(2026, 10, 10, 8, 0);
    });

    test(
        'Uses IDs 100000 + id*10 + 0/1/2 and cancels verified pending legacy IDs id*10 + 0/1/2',
        () async {
      // Existing pending notifications:
      // - 90000 (morning briefing - MUST NOT be touched)
      // - 90001 (heavy rain alert - MUST NOT be touched)
      // - 100050 (stale calendar reminder for deleted schedule id=5)
      // - 20, 21, 22 (verified legacy calendar reminders for schedule id=2)
      pendingNotifications.addAll([
        const PendingNotificationInfo(
          id: 90000,
          title: '🌤️ Selamat Pagi, Pak Tani!',
          body: 'Cuaca cerah',
        ),
        const PendingNotificationInfo(
          id: 90001,
          title: '🌧️ PERINGATAN HUJAN DERAS!',
          body: 'Hujan terdeteksi',
          payload: 'rain_alert',
        ),
        const PendingNotificationInfo(
          id: 100050,
          title: '📅 Pengingat Besok',
          body: 'Besok jam 07:00 ada kegiatan: Lama',
        ),
        const PendingNotificationInfo(
          id: 20,
          title: '📅 Pengingat Besok',
          body: 'Besok jam 07:30 ada kegiatan: Pemupukan Padi',
        ),
        const PendingNotificationInfo(
          id: 21,
          title: '⏰ 1 Jam Lagi!',
          body: '1 jam lagi jam 07:30 ada kegiatan: Pemupukan Padi',
        ),
        const PendingNotificationInfo(
          id: 22,
          title: '🌱 Waktunya: Pemupukan Padi',
          body: 'Sekarang saatnya kegiatan Pemupukan Padi.',
        ),
      ]);

      final scheduler = createScheduler();
      final futureUtc = DateTime(2026, 10, 15, 7, 30).toUtc().toIso8601String();

      await scheduler.reconcileCalendarReminders(
        [
          {
            'id': 2,
            'nama_tanaman': 'Pemupukan Padi',
            'tanggal_tanam': futureUtc,
          },
        ],
        knownScheduleIds: [2, 5],
      );

      // Scheduled IDs must be 100000 + 2*10 + 0/1/2
      expect(scheduled.map((e) => e.id).toList(), [100020, 100021, 100022]);

      // Verified pending legacy IDs for schedule 2 + stale 100050 must be cancelled;
      // non-pending legacy IDs 50/51/52 must NOT be blindly cancelled.
      expect(cancelledIds, containsAll([20, 21, 22, 100050]));
      expect(cancelledIds, isNot(contains(50)));
      expect(cancelledIds, isNot(contains(51)));
      expect(cancelledIds, isNot(contains(52)));

      // Other feature notifications (90000, 90001) must NEVER be cancelled
      expect(cancelledIds, isNot(contains(90000)));
      expect(cancelledIds, isNot(contains(90001)));
      expect(pendingIds(), containsAll([90000, 90001, 100020, 100021, 100022]));
    });

    test(
        'Fix 5: Protects HomeScreen ID 101 (colliding with schedule id=10) and non-calendar notifications at legacy IDs',
        () async {
      // Schedule id=10 has legacy IDs 100, 101, 102:
      // - 101 belongs to HomeScreen ('Info Tanaman') -> MUST NEVER be cancelled!
      // - 100 is a verified legacy calendar reminder -> MUST be cancelled!
      // - 102 is a non-calendar notification from another feature -> MUST NOT be cancelled!
      // - 9999 (test notification) & 90004 (smart watering) -> MUST NOT be cancelled!
      pendingNotifications.addAll([
        const PendingNotificationInfo(
          id: 100,
          title: '📅 Pengingat Besok',
          body: 'Besok jam 07:00 ada kegiatan: Padi',
        ),
        const PendingNotificationInfo(
          id: 101,
          title: 'Info Tanaman',
          body: 'Waspada cuaca panas',
        ),
        const PendingNotificationInfo(
          id: 102,
          title: 'Promo Pupuk Organik',
          body: 'Diskon khusus petani',
        ),
        const PendingNotificationInfo(
          id: 9999,
          title: '🧪 Test Notifikasi',
          body: 'Test',
          payload: 'test',
        ),
        const PendingNotificationInfo(
          id: 90004,
          title: '💧 Pengingat Penyiraman',
          body: 'Sudah 2 hari tidak hujan',
          payload: 'watering_reminder',
        ),
      ]);

      final scheduler = createScheduler();
      final futureUtc = DateTime(2026, 10, 15, 7, 0).toUtc().toIso8601String();

      await scheduler.reconcileCalendarReminders(
        [
          {
            'id': 10,
            'nama_tanaman': 'Padi',
            'tanggal_tanam': futureUtc,
          },
        ],
        knownScheduleIds: [10],
      );

      // Legacy ID 100 (verified calendar reminder) was cancelled
      expect(cancelledIds, contains(100));
      // HomeScreen ID 101, non-calendar ID 102, 9999, and 90004 were NEVER cancelled
      expect(cancelledIds, isNot(contains(101)));
      expect(cancelledIds, isNot(contains(102)));
      expect(cancelledIds, isNot(contains(9999)));
      expect(cancelledIds, isNot(contains(90004)));
      expect(pendingIds(), containsAll([101, 102, 9999, 90004, 100100, 100101, 100102]));
    });

    test('Respects user NotificationSettings toggles', () async {
      settings = const NotificationSettings(
        reminder1DayBefore: false,
        reminder1HourBefore: true,
        reminderAtTime: false,
      );

      final scheduler = createScheduler();
      final futureUtc = DateTime(2026, 10, 15, 9, 0).toUtc().toIso8601String();

      await scheduler.reconcileCalendarReminders([
        {
          'id': 3,
          'nama_tanaman': 'Penyiraman Cabai',
          'tanggal_tanam': futureUtc,
        },
      ]);

      // Only slot 1 (1 hour before) should be scheduled
      expect(scheduled.map((e) => e.id).toList(), [100031]);
    });

    test(
        'Single reconciliation path works through CalendarRepository add, edit, delete, logout',
        () async {
      final tempDir =
          await Directory.systemTemp.createTemp('agrinova_notif_repo_');
      try {
        Hive.init(tempDir.path);
        final scheduleBox = await Hive.openBox('plantingSchedule');
        final settingsBox = await Hive.openBox('settingsCache');

        final service = PlantingScheduleService(
          box: scheduleBox,
          settingsBox: settingsBox,
          userIdProvider: () => 'user-A',
          isOfflineProvider: () => true,
        );
        final scheduler = createScheduler();
        final repo = CalendarRepository(
          scheduleService: service,
          notificationScheduler: scheduler,
        );

        // 1. Add (same path used by CalendarBloc & chat_bubble.dart)
        final id = await repo.addSchedule(
          namaTanaman: 'Semprot Hama',
          tanggalTanam: DateTime(2026, 10, 16, 6, 30),
        );
        expect(
          pendingIds(),
          containsAll([
            100000 + id * 10 + 0,
            100000 + id * 10 + 1,
            100000 + id * 10 + 2,
          ]),
        );

        // 2. Delete cancels all reminders for that schedule
        await repo.deleteSchedule(id);
        expect(pendingIds().where((p) => p >= 100000), isEmpty);

        // 3. Add another then clearSchedulesForLogout cancels reminders
        await repo.addSchedule(
          namaTanaman: 'Panen Jagung',
          tanggalTanam: DateTime(2026, 10, 18, 7, 0),
        );
        expect(pendingIds().where((p) => p >= 100000).length, 3);

        await repo.clearSchedulesForLogout(userId: 'user-A');
        expect(pendingIds().where((p) => p >= 100000), isEmpty);
      } finally {
        await Hive.close();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test(
        'Fix 6: Mutation-triggered background sync via CalendarRepository reconciles reminders after server pull modifies/deletes schedules',
        () async {
      final tempDir =
          await Directory.systemTemp.createTemp('agrinova_notif_pull_');
      try {
        Hive.init(tempDir.path);
        final scheduleBox = await Hive.openBox('plantingSchedule');
        final settingsBox = await Hive.openBox('settingsCache');

        // Pre-seed a synced local schedule that was deleted on the server,
        // and put a brand new schedule on the server that isn't local yet.
        await scheduleBox.put(0, {
          'nama_tanaman': 'Dihapus Di Server',
          'tanggal_tanam': DateTime(2026, 10, 14, 8, 0).toUtc().toIso8601String(),
          'client_id': 'cid-remote-deleted',
          'owner_user_id': 'user-A',
          'cloud_id': 400,
          'sync_state': 'synced',
          'is_synced': true,
          'updated_at': '2026-10-01T00:00:00.000Z',
          'deleted_at': null,
          'local_rev': 1,
          'push_attempted': true,
        });

        final fakeRemote = _ServerPullFakeRemote([
          {
            'id': 401,
            'user_id': 'user-A',
            'plant_name': 'Jadwal Baru Dari Server',
            'planting_date': '2026-10-17',
            'scheduled_at':
                DateTime(2026, 10, 17, 9, 0).toUtc().toIso8601String(),
            'client_id': 'cid-from-server',
            'updated_at': '2026-10-05T00:00:00.000Z',
          },
        ]);

        final service = PlantingScheduleService(
          box: scheduleBox,
          settingsBox: settingsBox,
          remoteDataSource: fakeRemote,
          userIdProvider: () => 'user-A',
          isOfflineProvider: () => false,
        );
        final scheduler = createScheduler();
        final repo = CalendarRepository(
          scheduleService: service,
          notificationScheduler: scheduler,
        );

        // Trigger mutation online via CalendarRepository (triggers background sync + reconciliation)
        final addedId = await repo.addSchedule(
          namaTanaman: 'Tambah Online',
          tanggalTanam: DateTime(2026, 10, 16, 7, 0),
        );

        // Allow unawaited background sync + post-sync reconciliation to finish
        await Future<void>.delayed(const Duration(milliseconds: 100));

        // 1. Deleted server row (local key 0) must be pruned and have NO pending reminders
        expect(scheduleBox.get(0), isNull);
        expect(pendingIds(), isNot(contains(100000)));
        expect(pendingIds(), isNot(contains(100001)));
        expect(pendingIds(), isNot(contains(100002)));

        // 2. Both the added schedule AND the pulled server schedule must have reconciled reminders
        final schedules = await repo.fetchSchedules();
        expect(schedules.length, 2);
        final pulled = schedules.firstWhere(
          (s) => s['nama_tanaman'] == 'Jadwal Baru Dari Server',
        );
        final pulledId = pulled['id'] as int;

        expect(
          pendingIds(),
          containsAll([
            100000 + addedId * 10 + 0,
            100000 + addedId * 10 + 1,
            100000 + addedId * 10 + 2,
            100000 + pulledId * 10 + 0,
            100000 + pulledId * 10 + 1,
            100000 + pulledId * 10 + 2,
          ]),
        );
      } finally {
        await Hive.close();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
