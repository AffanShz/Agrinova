import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:agrinova/core/services/notification_scheduler.dart';
import 'package:agrinova/data/datasources/planting_schedule_service.dart';
import 'package:agrinova/data/models/notification_settings.dart';
import 'package:agrinova/data/repositories/calendar_repository.dart';

void main() {
  group('NotificationScheduler.reconcileCalendarReminders Tests', () {
    late List<int> pendingIds;
    late List<int> cancelledIds;
    late List<({int id, String title, String body, DateTime scheduledDate})>
        scheduled;
    late NotificationSettings settings;
    late DateTime fixedNow;

    NotificationScheduler createScheduler() {
      return NotificationScheduler.forTesting(
        settingsProvider: () => settings,
        getPendingIds: () async => List<int>.from(pendingIds),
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
          if (!pendingIds.contains(id)) {
            pendingIds.add(id);
          }
        },
        cancelNotification: (int id) async {
          cancelledIds.add(id);
          pendingIds.remove(id);
        },
        nowProvider: () => fixedNow,
      );
    }

    setUp(() {
      pendingIds = [];
      cancelledIds = [];
      scheduled = [];
      settings = const NotificationSettings(
        reminder1DayBefore: true,
        reminder1HourBefore: true,
        reminderAtTime: true,
      );
      fixedNow = DateTime(2026, 10, 10, 8, 0);
    });

    test('Uses IDs 100000 + id*10 + 0/1/2 and cancels legacy IDs id*10 + 0/1/2',
        () async {
      // Existing pending notifications:
      // - 90000 (morning briefing - MUST NOT be touched)
      // - 90001 (heavy rain alert - MUST NOT be touched)
      // - 100050 (stale calendar reminder for deleted schedule id=5)
      // - 20, 21, 22 (legacy IDs for schedule id=2)
      pendingIds.addAll([90000, 90001, 100050, 20, 21, 22]);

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

      // Legacy IDs for schedule 2 and 5 + stale 100050 must be cancelled
      expect(cancelledIds, containsAll([20, 21, 22, 50, 51, 52, 100050]));

      // Other feature notifications (90000, 90001) must NEVER be cancelled
      expect(cancelledIds, isNot(contains(90000)));
      expect(cancelledIds, isNot(contains(90001)));
      expect(pendingIds, containsAll([90000, 90001, 100020, 100021, 100022]));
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

    test('Single reconciliation path works through CalendarRepository add, edit, delete, logout',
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
          pendingIds,
          containsAll([
            100000 + id * 10 + 0,
            100000 + id * 10 + 1,
            100000 + id * 10 + 2,
          ]),
        );

        // 2. Delete cancels all reminders for that schedule
        await repo.deleteSchedule(id);
        expect(pendingIds.where((p) => p >= 100000), isEmpty);

        // 3. Add another then clearSchedulesForLogout cancels reminders
        await repo.addSchedule(
          namaTanaman: 'Panen Jagung',
          tanggalTanam: DateTime(2026, 10, 18, 7, 0),
        );
        expect(pendingIds.where((p) => p >= 100000).length, 3);

        await repo.clearSchedulesForLogout(userId: 'user-A');
        expect(pendingIds.where((p) => p >= 100000), isEmpty);
      } finally {
        await Hive.close();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
