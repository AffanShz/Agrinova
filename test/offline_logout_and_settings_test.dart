import 'dart:async';
import 'dart:io';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/core/services/notification_scheduler.dart';
import 'package:agrinova/data/datasources/planting_schedule_service.dart';
import 'package:agrinova/data/models/notification_settings.dart';
import 'package:agrinova/data/repositories/calendar_repository.dart';
import 'package:agrinova/features/settings/screens/settings_screen.dart';
import 'package:agrinova/logic/app_lifecycle/app_bloc.dart';

class _InMemoryAssetLoader extends AssetLoader {
  const _InMemoryAssetLoader();

  @override
  Future<Map<String, dynamic>?> load(String path, Locale locale) async {
    return {
      'profile': {'default_name': 'Petani'},
      'settings': {
        'title': 'Pengaturan',
        'offline_active': 'Mode offline aktif',
        'online_active': 'Mode online aktif',
      },
    };
  }
}

class _SlowRemote implements PlantingScheduleRemoteDataSource {
  final Completer<void> blocker = Completer<void>();
  int syncAttempts = 0;

  @override
  Future<List<Map<String, dynamic>>> fetchPage({
    required String userId,
    required int from,
    required int to,
  }) async {
    syncAttempts++;
    await blocker.future;
    return [];
  }

  @override
  Future<Map<String, dynamic>?> fetchByCloudId({
    required String userId,
    required int cloudId,
  }) async {
    syncAttempts++;
    await blocker.future;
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
  Future<Map<String, dynamic>> upsertModern(
      Map<String, dynamic> payload) async {
    syncAttempts++;
    await blocker.future;
    return {'id': 1, ...payload};
  }

  @override
  Future<Map<String, dynamic>> insertLegacy(
          Map<String, dynamic> payload) async =>
      {'id': 1, ...payload};

  @override
  Future<Map<String, dynamic>> updateByCloudId({
    required String userId,
    required int cloudId,
    required Map<String, dynamic> payload,
  }) async =>
      {'id': cloudId, ...payload};

  @override
  Future<void> deleteByCloudId({
    required String userId,
    required int cloudId,
  }) async {}

  @override
  Future<void> deleteByClientId({
    required String userId,
    required String clientId,
  }) async {}
}

void main() {
  late Directory tempDir;
  late CacheService cacheService;
  late List<int> cancelledNotificationIds;

  Future<void> openAllBoxes() async {
    for (final name in const [
      'weatherCache',
      'tipsCache',
      'pestsCache',
      'drugsCache',
      'locationCache',
      'settingsCache',
      'plantingSchedule',
      'notificationHistory',
      'chatSessionsCache',
    ]) {
      await Hive.openBox(name);
    }
  }

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/shared_preferences'),
      (MethodCall methodCall) async {
        if (methodCall.method == 'getAll') {
          return <String, Object>{};
        }
        return true;
      },
    );
    EasyLocalization.logger.enableBuildModes = [];
    await EasyLocalization.ensureInitialized();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agrinova_logout_test_');
    Hive.init(tempDir.path);
    await openAllBoxes();
    cacheService = CacheService.forTesting();
    cancelledNotificationIds = [];
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  NotificationScheduler buildFakeScheduler() {
    return NotificationScheduler.forTesting(
      settingsProvider: () => const NotificationSettings(),
      getPendingIds: () async => [100000, 100001, 100002],
      scheduleNotification: ({
        required int id,
        required String title,
        required String body,
        required DateTime scheduledDate,
      }) async {},
      cancelNotification: (int id) async {
        cancelledNotificationIds.add(id);
      },
    );
  }

  Widget buildTestApp({
    required CalendarRepository calendarRepository,
    required AppBloc appBloc,
    Future<void> Function()? signOutOverride,
    String activeUserId = 'user-A',
    Duration logoutSyncTimeout = const Duration(milliseconds: 120),
  }) {
    return EasyLocalization(
      supportedLocales: const [Locale('id'), Locale('en')],
      path: 'assets/translations',
      fallbackLocale: const Locale('id'),
      startLocale: const Locale('id'),
      saveLocale: false,
      assetLoader: const _InMemoryAssetLoader(),
      child: Builder(
        builder: (context) => RepositoryProvider<CalendarRepository>.value(
          value: calendarRepository,
          child: BlocProvider<AppBloc>.value(
            value: appBloc,
            child: MaterialApp(
              localizationsDelegates: context.localizationDelegates,
              supportedLocales: context.supportedLocales,
              locale: context.locale,
              home: SettingsScreen(
                cacheService: cacheService,
                signOutOverride: signOutOverride,
                activeUserIdOverride: () => activeUserId,
                logoutSyncTimeout: logoutSyncTimeout,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> flushAsync(WidgetTester tester, {int cycles = 20}) async {
    for (int i = 0; i < cycles; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> closeHive(WidgetTester tester) async {
    bool closed = false;
    final future = Hive.close().whenComplete(() => closed = true);
    for (int i = 0; i < 30 && !closed; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.runAsync(() => future.timeout(const Duration(seconds: 1)));
  }

  group('Offline Logout & SettingsScreen Tests', () {
    testWidgets(
        'Offline logout WITHOUT pending data clears local data & notifications even if signOut fails',
        (tester) async {
      await tester.runAsync(() => cacheService.setOfflineMode(true));

      final service = PlantingScheduleService(
        box: Hive.box('plantingSchedule'),
        settingsBox: Hive.box('settingsCache'),
        userIdProvider: () => 'user-A',
        isOfflineProvider: () => true,
      );
      final repo = CalendarRepository(
        scheduleService: service,
        notificationScheduler: buildFakeScheduler(),
      );
      final appBloc = AppBloc(
        cacheService: cacheService,
        calendarRepository: repo,
      );
      addTearDown(appBloc.close);
      appBloc.add(AppLoggedIn());
      await tester.pump();

      bool signOutCalled = false;
      await tester.pumpWidget(buildTestApp(
        calendarRepository: repo,
        appBloc: appBloc,
        signOutOverride: () async {
          signOutCalled = true;
          throw const SocketException('Offline signOut failed');
        },
      ));
      await tester.pump();

      await tester.scrollUntilVisible(find.byIcon(Icons.logout), 200);
      await tester.tap(find.byIcon(Icons.logout));
      await flushAsync(tester);

      expect(signOutCalled, isTrue);
      // No warning dialog should appear when pendingCount == 0
      expect(find.textContaining('belum tersimpan di server'), findsNothing);
      // Notifications cancelled and AppLoggedOut emitted -> AppLogin
      expect(cancelledNotificationIds, containsAll([100000, 100001, 100002]));
      expect(appBloc.state, isA<AppLogin>());
      await closeHive(tester);
    });

    testWidgets(
        'Offline logout WITH pending data shows warning dialog; Batal aborts, Tetap Keluar clears user-A data & preserves user-B pending',
        (tester) async {
      final box = Hive.box('plantingSchedule');
      await tester.runAsync(() async {
        await cacheService.setOfflineMode(true);

        // Seed 2 pending schedules for user-A and 1 pending schedule for user-B
        await box.put(0, {
          'nama_tanaman': 'Padi A1',
          'tanggal_tanam': '2026-10-20T01:00:00.000Z',
          'owner_user_id': 'user-A',
          'sync_state': 'pending_upsert',
          'is_synced': false,
          'local_rev': 1,
          'push_attempted': false,
        });
        await box.put(1, {
          'nama_tanaman': 'Padi A2',
          'tanggal_tanam': '2026-10-21T01:00:00.000Z',
          'owner_user_id': 'user-A',
          'sync_state': 'pending_upsert',
          'is_synced': false,
          'local_rev': 1,
          'push_attempted': false,
        });
        await box.put(2, {
          'nama_tanaman': 'Jagung B1',
          'tanggal_tanam': '2026-10-22T01:00:00.000Z',
          'owner_user_id': 'user-B',
          'sync_state': 'pending_upsert',
          'is_synced': false,
          'local_rev': 1,
          'push_attempted': false,
        });
      });

      final service = PlantingScheduleService(
        box: box,
        settingsBox: Hive.box('settingsCache'),
        userIdProvider: () => 'user-A',
        isOfflineProvider: () => true,
      );
      final repo = CalendarRepository(
        scheduleService: service,
        notificationScheduler: buildFakeScheduler(),
      );
      final appBloc = AppBloc(
        cacheService: cacheService,
        calendarRepository: repo,
      );
      addTearDown(appBloc.close);
      appBloc.add(AppLoggedIn());
      await tester.pump();

      await tester.pumpWidget(buildTestApp(
        calendarRepository: repo,
        appBloc: appBloc,
        signOutOverride: () async {
          throw const SocketException('Offline');
        },
      ));
      await tester.pump();

      // 1. Tap logout -> dialog appears with exact count & choices
      await tester.scrollUntilVisible(find.byIcon(Icons.logout), 200);
      await tester.tap(find.byIcon(Icons.logout));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Ada 2 jadwal yang belum tersimpan di server'),
        findsOneWidget,
      );
      expect(find.text('Batal'), findsOneWidget);
      expect(find.text('Tetap Keluar'), findsOneWidget);

      // 2. Tap Batal -> stays logged in, data intact
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();
      expect(appBloc.state, isA<AppReady>());
      expect(box.get(0), isNotNull);
      expect(box.get(1), isNotNull);
      expect(box.get(2), isNotNull);

      // 3. Tap logout again -> tap Tetap Keluar
      await tester.tap(find.byIcon(Icons.logout));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tetap Keluar'));
      await flushAsync(tester);

      // User-A schedules cleared, user-B pending schedule preserved, notifications cancelled
      expect(box.get(0), isNull);
      expect(box.get(1), isNull);
      expect(box.get(2), isNotNull);
      expect(box.get(2)['owner_user_id'], 'user-B');
      expect(cancelledNotificationIds, containsAll([100000, 100001, 100002]));
      expect(appBloc.state, isA<AppLogin>());
      await closeHive(tester);
    });

    testWidgets(
        'Online logout caps sync attempt at timeout then shows unsynced dialog',
        (tester) async {
      final box = Hive.box('plantingSchedule');
      await tester.runAsync(() async {
        await cacheService.setOfflineMode(false);
        await cacheService.setConnected(true);

        await box.put(0, {
          'nama_tanaman': 'Tomat Pending',
          'tanggal_tanam': '2026-10-20T01:00:00.000Z',
          'owner_user_id': 'user-A',
          'sync_state': 'pending_upsert',
          'is_synced': false,
          'local_rev': 1,
          'push_attempted': false,
        });
      });

      final slowRemote = _SlowRemote();
      final service = PlantingScheduleService(
        box: box,
        settingsBox: Hive.box('settingsCache'),
        remoteDataSource: slowRemote,
        userIdProvider: () => 'user-A',
        isOfflineProvider: () => false,
      );
      final repo = CalendarRepository(
        scheduleService: service,
        notificationScheduler: buildFakeScheduler(),
      );
      final appBloc = AppBloc(
        cacheService: cacheService,
        calendarRepository: repo,
      );
      addTearDown(appBloc.close);
      appBloc.add(AppLoggedIn());
      await tester.pump();

      await tester.pumpWidget(buildTestApp(
        calendarRepository: repo,
        appBloc: appBloc,
        logoutSyncTimeout: const Duration(milliseconds: 80),
      ));
      await tester.pump();

      await tester.scrollUntilVisible(find.byIcon(Icons.logout), 200);
      await tester.tap(find.byIcon(Icons.logout));
      // Advance FakeAsync past the capped timeout and flush any real async I/O
      await tester.pump(const Duration(milliseconds: 150));
      await flushAsync(tester, cycles: 5);
      await tester.pumpAndSettle();

      expect(slowRemote.syncAttempts, greaterThanOrEqualTo(1));
      expect(
        find.textContaining('Ada 1 jadwal yang belum tersimpan di server'),
        findsOneWidget,
      );

      // Clean up blocked future
      slowRemote.blocker.complete();
      await tester.tap(find.text('Batal'));
      await flushAsync(tester, cycles: 5);
      await tester.pumpAndSettle();
      await closeHive(tester);
    });

    testWidgets(
        'Toggling offline mode in SettingsScreen dispatches ToggleOfflineMode to AppBloc',
        (tester) async {
      await tester.runAsync(() async {
        await cacheService.setOfflineMode(false);
        await cacheService.setConnected(true);
      });

      final service = PlantingScheduleService(
        box: Hive.box('plantingSchedule'),
        settingsBox: Hive.box('settingsCache'),
        userIdProvider: () => 'user-A',
        isOfflineProvider: () => cacheService.getOfflineMode(),
      );
      final repo = CalendarRepository(
        scheduleService: service,
        notificationScheduler: buildFakeScheduler(),
      );
      final appBloc = AppBloc(
        cacheService: cacheService,
        calendarRepository: repo,
      );
      addTearDown(appBloc.close);
      appBloc.add(AppLoggedIn());
      await tester.pump();

      await tester.pumpWidget(buildTestApp(
        calendarRepository: repo,
        appBloc: appBloc,
      ));
      await tester.pump();

      final switchFinder = find.byType(Switch);
      expect(switchFinder, findsOneWidget);

      await tester.ensureVisible(switchFinder);
      await tester.pump();
      await tester.tap(switchFinder);
      await flushAsync(tester, cycles: 5);
      // Let AppToast auto-dismiss timer fire so no pending timers remain
      await tester.pump(const Duration(seconds: 5));

      expect((appBloc.state as AppReady).offlineModeEnabled, isTrue);
      expect(cacheService.getUserPrefOfflineMode(), isTrue);
      await closeHive(tester);
    });

    testWidgets(
        'Fix 4: Logout after sync timeout when signOut fails aborts in-flight sync so no schedules or notifications are written back',
        (tester) async {
      final box = Hive.box('plantingSchedule');
      final scheduledNotifications = <int>[];

      await tester.runAsync(() async {
        await cacheService.setOfflineMode(false);
        await cacheService.setConnected(true);

        await box.put(0, {
          'nama_tanaman': 'Tomat In-Flight',
          'tanggal_tanam':
              DateTime(2027, 10, 20, 8, 0).toUtc().toIso8601String(),
          'owner_user_id': 'user-A',
          'sync_state': 'pending_upsert',
          'is_synced': false,
          'local_rev': 1,
          'push_attempted': false,
        });
      });

      final slowRemote = _SlowRemote();
      final service = PlantingScheduleService(
        box: box,
        settingsBox: Hive.box('settingsCache'),
        remoteDataSource: slowRemote,
        // Even if signOut fails (offline), activeUserId still returns 'user-A'
        userIdProvider: () => 'user-A',
        isOfflineProvider: () => false,
      );
      final scheduler = NotificationScheduler.forTesting(
        settingsProvider: () => const NotificationSettings(),
        getPendingNotifications: () async => const [
          PendingNotificationInfo(id: 100000),
          PendingNotificationInfo(id: 100001),
          PendingNotificationInfo(id: 100002),
        ],
        scheduleNotification: ({
          required int id,
          required String title,
          required String body,
          required DateTime scheduledDate,
        }) async {
          scheduledNotifications.add(id);
        },
        cancelNotification: (int id) async {
          cancelledNotificationIds.add(id);
        },
      );
      final repo = CalendarRepository(
        scheduleService: service,
        notificationScheduler: scheduler,
      );
      final appBloc = AppBloc(
        cacheService: cacheService,
        calendarRepository: repo,
      );
      addTearDown(appBloc.close);
      appBloc.add(AppLoggedIn());
      await tester.pump();

      await tester.pumpWidget(buildTestApp(
        calendarRepository: repo,
        appBloc: appBloc,
        logoutSyncTimeout: const Duration(milliseconds: 60),
        signOutOverride: () async {
          throw const SocketException('Offline signOut failed');
        },
      ));
      await tester.pump();

      // 1. Tap logout -> sync times out while still in flight
      await tester.scrollUntilVisible(find.byIcon(Icons.logout), 200);
      await tester.tap(find.byIcon(Icons.logout));
      await tester.pump(const Duration(milliseconds: 120));
      await flushAsync(tester, cycles: 5);
      await tester.pumpAndSettle();

      // 2. Confirm Tetap Keluar -> invalidates sync epoch & clears local data
      await tester.tap(find.text('Tetap Keluar'));
      await flushAsync(tester);

      expect(box.isEmpty, isTrue);
      expect(appBloc.state, isA<AppLogin>());
      scheduledNotifications.clear();

      // 3. Now release the slow in-flight sync response after logout cleanup!
      slowRemote.blocker.complete();
      await flushAsync(tester);

      // In-flight sync MUST have aborted: nothing written back to Hive or scheduled as notifications
      expect(box.isEmpty, isTrue);
      expect(scheduledNotifications, isEmpty);
      await closeHive(tester);
    });

    test(
        'Minor Fix 2: CacheService.clearAllCache preserves other accounts pending schedules when activeUserId is null via lastScheduleUserId',
        () async {
      final scheduleBox = Hive.box('plantingSchedule');
      final settingsBox = Hive.box('settingsCache');

      await settingsBox.put('lastScheduleUserId', 'user-A');
      await scheduleBox.put(0, {
        'nama_tanaman': 'Pending A',
        'tanggal_tanam': '2026-10-20T01:00:00.000Z',
        'owner_user_id': 'user-A',
        'sync_state': 'pending_upsert',
        'is_synced': false,
      });
      await scheduleBox.put(1, {
        'nama_tanaman': 'Pending B',
        'tanggal_tanam': '2026-10-21T01:00:00.000Z',
        'owner_user_id': 'user-B',
        'sync_state': 'pending_upsert',
        'is_synced': false,
      });
      await scheduleBox.put(2, {
        'nama_tanaman': 'Synced B',
        'tanggal_tanam': '2026-10-22T01:00:00.000Z',
        'owner_user_id': 'user-B',
        'sync_state': 'synced',
        'is_synced': true,
      });

      // activeUserId is null (e.g. offline/revoked session)
      await cacheService.clearAllCache(
        preserveOtherUsersPendingSchedulesForUserId: null,
      );

      expect(scheduleBox.get(0), isNull); // user-A (lastScheduleUserId) cleared
      expect(scheduleBox.get(1), isNotNull); // user-B pending preserved!
      expect(scheduleBox.get(1)['owner_user_id'], 'user-B');
      expect(scheduleBox.get(2), isNull); // synced entry cleared

      await Hive.close();
    });
  });
}
