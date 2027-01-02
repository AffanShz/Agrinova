import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:agrinova/core/services/notification_scheduler.dart';
import 'package:agrinova/data/datasources/planting_schedule_service.dart';
import 'package:agrinova/data/models/notification_settings.dart';
import 'package:agrinova/data/repositories/calendar_repository.dart';
import 'package:agrinova/features/calendar/bloc/calendar_bloc.dart';

/// Fake in-memory remote datasource untuk pengujian deterministik.
class FakeRemoteDataSource implements PlantingScheduleRemoteDataSource {
  final List<Map<String, dynamic>> rows = [];
  int _nextCloudId = 100;

  // Hooks & fault injection
  bool failNextUpsertAfterInsert = false;
  bool failNextInsertLegacyAfterInsert = false;
  bool failNextFetchPageWithNetwork = false;
  String? legacySchemaErrorCode; // 'PGRST204', '42703', '42P10'
  Object? Function(Map<String, dynamic> payload)? onBeforeUpsert;
  Future<void> Function()? onUpsertDelay;
  Future<void> Function()? onUpdateDelay;
  Future<void> Function()? onDeleteDelay;
  Future<void> Function()? onFetchPageDelay;

  int upsertCalls = 0;
  int insertLegacyCalls = 0;
  int updateCalls = 0;
  int deleteByCloudIdCalls = 0;
  int deleteByClientIdCalls = 0;
  int fetchPageCalls = 0;

  @override
  Future<List<Map<String, dynamic>>> fetchPage({
    required String userId,
    required int from,
    required int to,
  }) async {
    fetchPageCalls++;
    if (onFetchPageDelay != null) {
      await onFetchPageDelay!();
    }
    if (failNextFetchPageWithNetwork) {
      failNextFetchPageWithNetwork = false;
      throw const SocketException('Network unavailable');
    }
    final userRows = rows
        .where((r) => r['user_id'] == userId)
        .map((r) => Map<String, dynamic>.from(r))
        .toList()
      ..sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));

    if (from >= userRows.length) return [];
    final end = (to + 1).clamp(0, userRows.length);
    return userRows.sublist(from, end);
  }

  @override
  Future<Map<String, dynamic>?> fetchByCloudId({
    required String userId,
    required int cloudId,
  }) async {
    for (final row in rows) {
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
  }) async {
    final matches = <Map<String, dynamic>>[];
    for (final row in rows) {
      if (row['user_id'] == userId &&
          row['plant_name'] == plantName &&
          row['planting_date'] == plantingDate &&
          row['notes'] == notes) {
        matches.add(Map<String, dynamic>.from(row));
      }
    }
    matches.sort((a, b) => (a['id'] as int).compareTo(b['id'] as int));
    return matches;
  }

  @override
  Future<Map<String, dynamic>> upsertModern(
      Map<String, dynamic> payload) async {
    upsertCalls++;
    if (onUpsertDelay != null) {
      await onUpsertDelay!();
    }
    if (legacySchemaErrorCode != null) {
      throw PostgrestException(
        message: 'Column or constraint missing',
        code: legacySchemaErrorCode,
      );
    }
    if (onBeforeUpsert != null) {
      final err = onBeforeUpsert!(payload);
      if (err != null) throw err;
    }

    final userId = payload['user_id'];
    final clientId = payload['client_id'];
    final existingIdx = rows.indexWhere(
      (r) => r['user_id'] == userId && r['client_id'] == clientId,
    );

    Map<String, dynamic> saved;
    if (existingIdx != -1) {
      saved = {
        ...rows[existingIdx],
        ...payload,
      };
      rows[existingIdx] = saved;
    } else {
      saved = {
        'id': _nextCloudId++,
        ...payload,
      };
      rows.add(saved);
    }

    if (failNextUpsertAfterInsert) {
      failNextUpsertAfterInsert = false;
      throw const SocketException('Connection reset before response');
    }

    return Map<String, dynamic>.from(saved);
  }

  @override
  Future<Map<String, dynamic>> insertLegacy(
      Map<String, dynamic> payload) async {
    insertLegacyCalls++;
    final saved = {
      'id': _nextCloudId++,
      'user_id': payload['user_id'],
      'plant_name': payload['plant_name'],
      'planting_date': payload['planting_date'],
      'notes': payload['notes'],
    };
    rows.add(saved);
    if (failNextInsertLegacyAfterInsert) {
      failNextInsertLegacyAfterInsert = false;
      throw const SocketException('Connection reset after legacy insert');
    }
    return Map<String, dynamic>.from(saved);
  }

  @override
  Future<Map<String, dynamic>> updateByCloudId({
    required String userId,
    required int cloudId,
    required Map<String, dynamic> payload,
  }) async {
    updateCalls++;
    if (onUpdateDelay != null) {
      await onUpdateDelay!();
    }
    if (legacySchemaErrorCode != null && payload.containsKey('scheduled_at')) {
      throw PostgrestException(
        message: 'Column scheduled_at not found',
        code: legacySchemaErrorCode,
      );
    }
    final idx =
        rows.indexWhere((r) => r['id'] == cloudId && r['user_id'] == userId);
    if (idx == -1) {
      throw const PostgrestException(message: 'Not found', code: 'PGRST116');
    }
    rows[idx] = {
      ...rows[idx],
      ...payload,
    };
    return Map<String, dynamic>.from(rows[idx]);
  }

  @override
  Future<void> deleteByCloudId({
    required String userId,
    required int cloudId,
  }) async {
    deleteByCloudIdCalls++;
    if (onDeleteDelay != null) {
      await onDeleteDelay!();
    }
    rows.removeWhere((r) => r['id'] == cloudId && r['user_id'] == userId);
  }

  @override
  Future<void> deleteByClientId({
    required String userId,
    required String clientId,
  }) async {
    deleteByClientIdCalls++;
    if (legacySchemaErrorCode != null) {
      throw PostgrestException(
        message: 'Column client_id not found',
        code: legacySchemaErrorCode,
      );
    }
    rows.removeWhere(
        (r) => r['client_id'] == clientId && r['user_id'] == userId);
  }
}

void main() {
  late Directory tempDir;
  late Box scheduleBox;
  late Box settingsBox;
  late FakeRemoteDataSource remote;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agrinova_sched_test_');
    Hive.init(tempDir.path);
    scheduleBox = await Hive.openBox('plantingSchedule');
    settingsBox = await Hive.openBox('settingsCache');
    remote = FakeRemoteDataSource();
  });

  tearDown(() async {
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  PlantingScheduleService buildService({
    String? Function()? userIdProvider,
    bool Function()? isOfflineProvider,
    DateTime Function()? clock,
    Duration? localUtcOffsetOverride,
    int pageSize = 1000,
  }) {
    return PlantingScheduleService(
      box: scheduleBox,
      settingsBox: settingsBox,
      remoteDataSource: remote,
      userIdProvider: userIdProvider ?? () => 'user-A',
      isOfflineProvider: isOfflineProvider ?? () => false,
      clock: clock,
      localUtcOffsetOverride: localUtcOffsetOverride,
      pageSize: pageSize,
    );
  }

  group('Offline-first CRUD & Sync without duplicates', () {
    test('Add / edit / delete while offline then sync when online without duplicates',
        () async {
      bool offline = true;
      var now = DateTime.utc(2026, 10, 1, 8, 0);
      final service = buildService(
        isOfflineProvider: () => offline,
        clock: () => now,
      );

      // 1. Add offline
      final id1 = await service.addSchedule(
        namaTanaman: 'Padi Ciherang',
        tanggalTanam: DateTime.utc(2026, 10, 15, 7, 30),
        catatan: 'Pemupukan dasar',
      );
      final id2 = await service.addSchedule(
        namaTanaman: 'Cabai Rawit',
        tanggalTanam: DateTime.utc(2026, 10, 16, 6, 0),
      );

      expect(remote.rows, isEmpty);
      expect(service.countUnsyncedSchedules(), 2);

      // 2. Edit id1 offline
      now = now.add(const Duration(minutes: 5));
      await service.updateSchedule(
        id: id1,
        namaTanaman: 'Padi Inpari 32',
        tanggalTanam: DateTime.utc(2026, 10, 15, 8, 15),
        catatan: 'Pemupukan susulan',
      );

      // 3. Go online & sync
      offline = false;
      await service.syncPendingSchedules();

      expect(remote.rows.length, 2);
      expect(service.countUnsyncedSchedules(), 0);

      final syncedList = await service.fetchSchedules();
      expect(syncedList.length, 2);
      // Hive integer keys must NEVER be overwritten with cloud_id (100, 101)
      expect(syncedList.map((e) => e['id']).toSet(), {id1, id2});
      expect(syncedList.firstWhere((e) => e['id'] == id1)['nama_tanaman'],
          'Padi Inpari 32');
      expect(syncedList.firstWhere((e) => e['id'] == id1)['cloud_id'],
          isNotNull);

      // 4. Go offline, delete id2 (already synced -> tombstone), then sync online
      offline = true;
      now = now.add(const Duration(minutes: 5));
      await service.deleteSchedule(id2);

      // Hidden from active list, still tombstone in Hive
      final activeWhileOffline = await service.fetchSchedules();
      expect(activeWhileOffline.length, 1);
      expect(activeWhileOffline.first['id'], id1);
      expect(scheduleBox.get(id2)['sync_state'], 'pending_delete');
      expect(scheduleBox.get(id2)['deleted_at'], isNotNull);

      offline = false;
      await service.syncPendingSchedules();

      expect(remote.rows.length, 1);
      expect(scheduleBox.get(id2), isNull);
      expect(service.countUnsyncedSchedules(), 0);

      // Re-syncing must not create duplicates
      await service.syncPendingSchedules();
      expect(remote.rows.length, 1);
      expect((await service.fetchSchedules()).length, 1);
    });

    test('Delete of never-pushed entry deletes immediately from Hive', () async {
      final service = buildService(isOfflineProvider: () => true);

      final id = await service.addSchedule(
        namaTanaman: 'Jagung',
        tanggalTanam: DateTime.utc(2026, 11, 1, 9, 0),
      );

      final before = scheduleBox.get(id) as Map;
      expect(before['cloud_id'], isNull);
      expect(before['push_attempted'], isFalse);

      await service.deleteSchedule(id);

      expect(scheduleBox.get(id), isNull);
      expect(remote.deleteByCloudIdCalls, 0);
      expect(remote.deleteByClientIdCalls, 0);
    });

    test('Lost insert response retried without duplicates via (user_id, client_id)',
        () async {
      bool offline = true;
      final service = buildService(isOfflineProvider: () => offline);

      final id = await service.addSchedule(
        namaTanaman: 'Tomat',
        tanggalTanam: DateTime.utc(2026, 10, 20, 7, 0),
      );

      // Go online, first upsert inserts on server but drops response
      offline = false;
      remote.failNextUpsertAfterInsert = true;
      await service.syncPendingSchedules();

      // Server has 1 row, local still pending_upsert with push_attempted=true
      expect(remote.rows.length, 1);
      final afterDrop = scheduleBox.get(id) as Map;
      expect(afterDrop['sync_state'], 'pending_upsert');
      expect(afterDrop['push_attempted'], isTrue);
      expect(afterDrop['cloud_id'], isNull);

      // Retry sync -> upsert with same client_id adopts existing row, NO duplicate!
      await service.syncPendingSchedules();
      expect(remote.rows.length, 1);
      final afterRetry = scheduleBox.get(id) as Map;
      expect(afterRetry['sync_state'], 'synced');
      expect(afterRetry['cloud_id'], remote.rows.first['id']);
    });
  });

  group('Single-flight, Mid-sync failures & In-flight mutations', () {
    test('Two concurrent sync calls run single-flight and execute follow-up pass',
        () async {
      bool offline = true;
      final service = buildService(isOfflineProvider: () => offline);

      await service.addSchedule(
        namaTanaman: 'Kedelai',
        tanggalTanam: DateTime.utc(2026, 10, 21, 6, 0),
      );

      final firstUpsertStarted = Completer<void>();
      final releaseFirstUpsert = Completer<void>();
      int concurrentUpserts = 0;
      int maxConcurrent = 0;

      remote.onUpsertDelay = () async {
        concurrentUpserts++;
        if (concurrentUpserts > maxConcurrent) {
          maxConcurrent = concurrentUpserts;
        }
        if (!firstUpsertStarted.isCompleted) {
          firstUpsertStarted.complete();
          await releaseFirstUpsert.future;
        }
        concurrentUpserts--;
      };

      offline = false;
      final f1 = service.syncPendingSchedules();
      await firstUpsertStarted.future;

      // Second concurrent call while f1 is in flight
      final f2 = service.syncPendingSchedules();
      releaseFirstUpsert.complete();

      await Future.wait([f1, f2]);

      expect(maxConcurrent, 1);
      // Initial pass + follow-up rerun pass -> 2 fetchPage calls
      expect(remote.fetchPageCalls, 2);
      expect(remote.rows.length, 1);
    });

    test('Single item non-network error does not abort others; network error stops pass and skips pull',
        () async {
      bool offline = true;
      final service = buildService(isOfflineProvider: () => offline);

      final idBad = await service.addSchedule(
        namaTanaman: 'BAD_ITEM',
        tanggalTanam: DateTime.utc(2026, 10, 22, 6, 0),
      );
      final idGood = await service.addSchedule(
        namaTanaman: 'GOOD_ITEM',
        tanggalTanam: DateTime.utc(2026, 10, 22, 7, 0),
      );

      remote.onBeforeUpsert = (payload) {
        if (payload['plant_name'] == 'BAD_ITEM') {
          return const PostgrestException(
            message: 'Check constraint violation',
            code: '23514',
          );
        }
        return null;
      };

      offline = false;
      await service.syncPendingSchedules();

      // Good item synced, bad item stayed pending, pull ran
      expect(scheduleBox.get(idGood)['sync_state'], 'synced');
      expect(scheduleBox.get(idBad)['sync_state'], 'pending_upsert');
      expect(remote.fetchPageCalls, 1);

      // Now test network error stops pass and skips pull
      remote.fetchPageCalls = 0;
      remote.onBeforeUpsert = (_) => const SocketException('Offline');
      await service.syncPendingSchedules();
      expect(remote.fetchPageCalls, 0);
    });

    test('Edit occurring while insert sync is in flight preserves edit and reruns',
        () async {
      bool offline = true;
      var now = DateTime.utc(2026, 10, 1, 8, 0);
      final service = buildService(
        isOfflineProvider: () => offline,
        clock: () => now,
      );

      final id = await service.addSchedule(
        namaTanaman: 'Versi Awal',
        tanggalTanam: DateTime.utc(2026, 10, 25, 6, 0),
      );

      final upsertStarted = Completer<void>();
      final releaseUpsert = Completer<void>();
      bool first = true;

      remote.onUpsertDelay = () async {
        if (first) {
          first = false;
          upsertStarted.complete();
          await releaseUpsert.future;
        }
      };

      offline = false;
      final syncFuture = service.syncPendingSchedules();
      await upsertStarted.future;

      // User edits while insert is in flight
      now = now.add(const Duration(seconds: 10));
      await service.updateSchedule(
        id: id,
        namaTanaman: 'Versi Revisi',
        tanggalTanam: DateTime.utc(2026, 10, 25, 8, 30),
      );

      releaseUpsert.complete();
      await syncFuture;

      expect(remote.rows.length, 1);
      expect(remote.rows.first['plant_name'], 'Versi Revisi');
      expect(scheduleBox.get(id)['nama_tanaman'], 'Versi Revisi');
      expect(scheduleBox.get(id)['sync_state'], 'synced');
    });

    test('Delete occurring while insert sync is in flight tombstones and deletes on rerun',
        () async {
      bool offline = true;
      final service = buildService(isOfflineProvider: () => offline);

      final id = await service.addSchedule(
        namaTanaman: 'Akan Dihapus',
        tanggalTanam: DateTime.utc(2026, 10, 26, 6, 0),
      );

      final upsertStarted = Completer<void>();
      final releaseUpsert = Completer<void>();
      bool first = true;

      remote.onUpsertDelay = () async {
        if (first) {
          first = false;
          upsertStarted.complete();
          await releaseUpsert.future;
        }
      };

      offline = false;
      final syncFuture = service.syncPendingSchedules();
      await upsertStarted.future;

      // Because push_attempted was already marked true, delete creates tombstone
      await service.deleteSchedule(id);
      expect(scheduleBox.get(id)['sync_state'], 'pending_delete');

      releaseUpsert.complete();
      await syncFuture;

      // Rerun pass deleted the row from server and removed local tombstone
      expect(remote.rows, isEmpty);
      expect(scheduleBox.get(id), isNull);
    });

    test('Paginated pull fetches all pages before deleting missing local synced rows',
        () async {
      // Seed 5 rows on server, use pageSize = 2 -> 3 pages
      for (int i = 1; i <= 5; i++) {
        remote.rows.add({
          'id': 200 + i,
          'user_id': 'user-A',
          'plant_name': 'Tanaman $i',
          'planting_date': '2026-10-0$i',
          'scheduled_at': '2026-10-0${i}T01:00:00.000Z',
          'client_id': 'cid-$i',
          'updated_at': '2026-10-01T00:00:00.000Z',
        });
      }

      // Local has row 205 (on page 3) + stale row 999 (deleted on server)
      await scheduleBox.put(1, {
        'nama_tanaman': 'Tanaman 5',
        'tanggal_tanam': '2026-10-05T01:00:00.000Z',
        'client_id': 'cid-5',
        'owner_user_id': 'user-A',
        'cloud_id': 205,
        'sync_state': 'synced',
        'is_synced': true,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': null,
        'local_rev': 1,
        'push_attempted': true,
      });
      await scheduleBox.put(2, {
        'nama_tanaman': 'Sudah Dihapus Di Server',
        'tanggal_tanam': '2026-10-06T01:00:00.000Z',
        'client_id': 'cid-999',
        'owner_user_id': 'user-A',
        'cloud_id': 999,
        'sync_state': 'synced',
        'is_synced': true,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': null,
        'local_rev': 1,
        'push_attempted': true,
      });

      final service = buildService(pageSize: 2);
      await service.syncPendingSchedules();

      expect(remote.fetchPageCalls, 3);
      final local = await service.fetchSchedules();
      expect(local.length, 5);
      expect(local.any((e) => e['cloud_id'] == 205), isTrue);
      expect(local.any((e) => e['cloud_id'] == 999), isFalse);
    });
  });

  group('Legacy Hive Normalization & Ownership Rules', () {
    test('Normalizes legacy entries and claims only when lastScheduleUserId is empty or matches',
        () async {
      // Legacy Hive entry missing all new fields
      await scheduleBox.put(10, {
        'nama_tanaman': 'Padi Legacy',
        'tanggal_tanam': '2026-10-15T06:30:00.000',
        'catatan': 'Catatan lama',
        'is_synced': false,
        'cloud_id': null,
      });

      // Case 1: lastScheduleUserId is empty -> active user-A claims it
      final serviceA = buildService(
        userIdProvider: () => 'user-A',
        isOfflineProvider: () => true,
      );
      final listA = await serviceA.fetchSchedules();
      expect(listA.length, 1);
      expect(listA.first['id'], 10);
      expect(listA.first['owner_user_id'], 'user-A');
      expect(listA.first['client_id'], isNotEmpty);
      expect(listA.first['sync_state'], 'pending_upsert');
      expect(listA.first['local_rev'], 1);
      expect(listA.first['push_attempted'], isFalse);
      expect(settingsBox.get('lastScheduleUserId'), 'user-A');

      // Case 2: Another unowned legacy entry exists, lastScheduleUserId is 'user-A',
      // now user-B logs in -> user-B MUST NOT claim it!
      await scheduleBox.put(11, {
        'nama_tanaman': 'Jagung Legacy A',
        'tanggal_tanam': '2026-10-16T07:00:00.000',
        'is_synced': false,
      });
      final serviceB = buildService(
        userIdProvider: () => 'user-B',
        isOfflineProvider: () => true,
      );
      final listB = await serviceB.fetchSchedules();
      expect(listB, isEmpty);
      expect(scheduleBox.get(11)['owner_user_id'], 'user-A');
    });
  });

  group('Indonesian Timezone Tests (WIB +7, WITA +8, WIT +9)', () {
    for (final tzCase in const [
      (name: 'WIB (UTC+7)', offset: Duration(hours: 7)),
      (name: 'WITA (UTC+8)', offset: Duration(hours: 8)),
      (name: 'WIT (UTC+9)', offset: Duration(hours: 9)),
    ]) {
      test('Preserves 00:30 and 23:30 across ${tzCase.name}', () async {
        final service = buildService(
          isOfflineProvider: () => true,
          localUtcOffsetOverride: tzCase.offset,
        );

        // User picks 2026-10-15 00:30 and 2026-10-15 23:30 in local zone
        final earlyUtc = service.fromLocalWallTime(2026, 10, 15, 0, 30);
        final lateUtc = service.fromLocalWallTime(2026, 10, 15, 23, 30);

        final idEarly = await service.addSchedule(
          namaTanaman: 'Siram Dini Hari',
          tanggalTanam: earlyUtc,
        );
        final idLate = await service.addSchedule(
          namaTanaman: 'Cek Malam',
          tanggalTanam: lateUtc,
        );

        // Stored in Hive as UTC ISO-8601
        final rawEarly = scheduleBox.get(idEarly)['tanggal_tanam'] as String;
        final rawLate = scheduleBox.get(idLate)['tanggal_tanam'] as String;
        expect(rawEarly.endsWith('Z'), isTrue);
        expect(rawLate.endsWith('Z'), isTrue);

        // Round-trip back to local wall time preserves exact date & HH:mm
        final localEarly = service.toLocalWallTime(DateTime.parse(rawEarly));
        final localLate = service.toLocalWallTime(DateTime.parse(rawLate));

        expect(localEarly.year, 2026);
        expect(localEarly.month, 10);
        expect(localEarly.day, 15);
        expect(localEarly.hour, 0);
        expect(localEarly.minute, 30);

        expect(localLate.year, 2026);
        expect(localLate.month, 10);
        expect(localLate.day, 15);
        expect(localLate.hour, 23);
        expect(localLate.minute, 30);

        // Sync online and verify server receives both scheduled_at (UTC) and local planting_date
        final onlineService = buildService(
          isOfflineProvider: () => false,
          localUtcOffsetOverride: tzCase.offset,
        );
        await onlineService.syncPendingSchedules();

        expect(remote.rows.length, 2);
        for (final row in remote.rows) {
          expect(row['planting_date'], '2026-10-15');
          expect((row['scheduled_at'] as String).endsWith('Z'), isTrue);
        }
      });
    }
  });

  group('Multi-Account Isolation', () {
    test('Account switching does not push or delete another account pending data',
        () async {
      String activeUser = 'user-A';
      bool offline = true;
      final service = buildService(
        userIdProvider: () => activeUser,
        isOfflineProvider: () => offline,
      );

      final idA = await service.addSchedule(
        namaTanaman: 'Milik Akun A',
        tanggalTanam: DateTime.utc(2026, 10, 18, 6, 0),
      );

      // Switch to user-B and go online
      activeUser = 'user-B';
      offline = false;
      await service.syncPendingSchedules();

      // Akun A's pending schedule must NOT be pushed and must NOT be deleted
      expect(remote.rows, isEmpty);
      expect(scheduleBox.get(idA), isNotNull);
      expect(scheduleBox.get(idA)['owner_user_id'], 'user-A');
      expect(scheduleBox.get(idA)['sync_state'], 'pending_upsert');
      expect(await service.fetchSchedules(), isEmpty);
    });

    test('Active user changing mid-sync aborts without writing', () async {
      String activeUser = 'user-A';
      bool offline = true;
      final service = buildService(
        userIdProvider: () => activeUser,
        isOfflineProvider: () => offline,
      );

      final idA = await service.addSchedule(
        namaTanaman: 'Akun A',
        tanggalTanam: DateTime.utc(2026, 10, 19, 6, 0),
      );

      final started = Completer<void>();
      final release = Completer<void>();
      remote.onUpsertDelay = () async {
        started.complete();
        await release.future;
      };

      offline = false;
      final syncFuture = service.syncPendingSchedules();
      await started.future;

      // Switch account mid-sync
      activeUser = 'user-B';
      release.complete();
      await syncFuture;

      // Must abort without marking user-A's entry as synced
      expect(scheduleBox.get(idA)['sync_state'], 'pending_upsert');
    });
  });

  group('Two-Device Conflict Resolution', () {
    test('Latest updated_at wins (server newer beats older local edit)', () async {
      // Seed synced row locally
      await scheduleBox.put(1, {
        'nama_tanaman': 'Edit Lama Lokal',
        'tanggal_tanam': '2026-10-15T01:00:00.000Z',
        'catatan': 'Lokal',
        'client_id': 'cid-conflict',
        'owner_user_id': 'user-A',
        'cloud_id': 500,
        'sync_state': 'pending_upsert',
        'is_synced': false,
        'updated_at': '2026-10-10T08:00:00.000Z',
        'deleted_at': null,
        'local_rev': 2,
        'push_attempted': true,
      });

      // Server has a newer edit from device 2
      remote.rows.add({
        'id': 500,
        'user_id': 'user-A',
        'plant_name': 'Edit Baru Perangkat 2',
        'planting_date': '2026-10-15',
        'scheduled_at': '2026-10-15T03:00:00.000Z',
        'notes': 'Dari perangkat 2',
        'client_id': 'cid-conflict',
        'updated_at': '2026-10-10T09:00:00.000Z',
      });

      final service = buildService();
      await service.syncPendingSchedules();

      expect(remote.updateCalls, 0);
      expect(scheduleBox.get(1)['nama_tanaman'], 'Edit Baru Perangkat 2');
      expect(scheduleBox.get(1)['sync_state'], 'synced');
    });

    test('Row already deleted on server is not resurrected by local edit',
        () async {
      await scheduleBox.put(1, {
        'nama_tanaman': 'Edit Lokal Setelah Dihapus',
        'tanggal_tanam': '2026-10-15T01:00:00.000Z',
        'client_id': 'cid-deleted',
        'owner_user_id': 'user-A',
        'cloud_id': 501,
        'sync_state': 'pending_upsert',
        'is_synced': false,
        'updated_at': '2026-10-10T10:00:00.000Z',
        'deleted_at': null,
        'local_rev': 2,
        'push_attempted': true,
      });

      // Row 501 does NOT exist in remote.rows (deleted on another device)
      final service = buildService();
      await service.syncPendingSchedules();

      expect(remote.rows, isEmpty);
      expect(remote.updateCalls, 0);
      expect(scheduleBox.get(1), isNull);
    });
  });

  group('Legacy DB Schema Fallback (PGRST204 / 42703 / 42P10)', () {
    for (final errorCode in const ['PGRST204', '42703', '42P10']) {
      test('Falls back on $errorCode, preserves local HH:mm, avoids duplicate insert, retries modern next session',
          () async {
        remote.legacySchemaErrorCode = errorCode;
        bool offline = true;
        final serviceSession1 = buildService(
          isOfflineProvider: () => offline,
          localUtcOffsetOverride: const Duration(hours: 7),
        );

        final localTimeUtc =
            serviceSession1.fromLocalWallTime(2026, 10, 20, 14, 45);
        final id = await serviceSession1.addSchedule(
          namaTanaman: 'Penyiraman Cabai',
          tanggalTanam: localTimeUtc,
          catatan: 'Sore hari',
        );

        // Simulate retry after uncertain/lost response (push_attempted == true)
        final rawRecord = Map<String, dynamic>.from(scheduleBox.get(id) as Map);
        rawRecord['push_attempted'] = true;
        await scheduleBox.put(id, rawRecord);

        // Pre-insert an identical legacy row on server to test duplicate avoidance on retry
        remote.rows.add({
          'id': 700,
          'user_id': 'user-A',
          'plant_name': 'Penyiraman Cabai',
          'planting_date': '2026-10-20',
          'notes': 'Sore hari',
        });

        offline = false;
        await serviceSession1.syncPendingSchedules();

        expect(serviceSession1.isUsingLegacySchema, isTrue);
        // Should adopt existing matching row 700 instead of inserting duplicate
        expect(remote.insertLegacyCalls, 0);
        expect(remote.rows.length, 1);
        expect(scheduleBox.get(id)['cloud_id'], 700);
        expect(scheduleBox.get(id)['sync_state'], 'synced');

        // Activity hour/minute (14:45 WIB) must be preserved after legacy pull!
        final pulled = serviceSession1
            .toLocalWallTime(DateTime.parse(scheduleBox.get(id)['tanggal_tanam']));
        expect(pulled.hour, 14);
        expect(pulled.minute, 45);

        // Next session tries modern schema again
        remote.legacySchemaErrorCode = null;
        final serviceSession2 = buildService(
          isOfflineProvider: () => false,
          localUtcOffsetOverride: const Duration(hours: 7),
        );
        expect(serviceSession2.isUsingLegacySchema, isFalse);
      });
    }
  });

  group('CalendarBloc notification on sync completion', () {
    test('CalendarBloc reloads automatically when sync completes', () async {
      remote.rows.add({
        'id': 800,
        'user_id': 'user-A',
        'plant_name': 'Jadwal Dari Server',
        'planting_date': '2026-10-30',
        'scheduled_at': '2026-10-30T01:00:00.000Z',
        'client_id': 'cid-800',
        'updated_at': '2026-10-01T00:00:00.000Z',
      });

      final service = buildService();
      final repo = CalendarRepository(scheduleService: service);
      final bloc = CalendarBloc(calendarRepository: repo);

      bloc.add(LoadSchedules());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect((bloc.state as CalendarLoaded).schedules, isEmpty);

      await repo.syncPendingSchedules();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect((bloc.state as CalendarLoaded).schedules.length, 1);
      expect((bloc.state as CalendarLoaded).schedules.first['nama_tanaman'],
          'Jadwal Dari Server');

      await bloc.close();
    });

    test(
        'RefreshSchedules preserves selectedDate & focusedDate even during transient states',
        () async {
      final service = buildService(isOfflineProvider: () => true);
      final repo = CalendarRepository(scheduleService: service);
      final bloc = CalendarBloc(calendarRepository: repo);

      bloc.add(LoadSchedules());
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final pickedDate = DateTime(2026, 12, 25);
      bloc.add(SelectDate(date: pickedDate));
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Add schedule emits CalendarScheduleAdded (transient) while onSchedulesChanged fires RefreshSchedules
      bloc.add(AddSchedule(
        namaTanaman: 'Tanam Akhir Tahun',
        tanggalTanam: DateTime(2026, 12, 25, 8, 0),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 200));

      final loaded = bloc.state as CalendarLoaded;
      expect(loaded.selectedDate, pickedDate);
      expect(loaded.focusedDate, pickedDate);

      // Explicit RefreshSchedules also preserves the picked date
      bloc.add(RefreshSchedules());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final refreshed = bloc.state as CalendarLoaded;
      expect(refreshed.selectedDate, pickedDate);
      expect(refreshed.focusedDate, pickedDate);

      await bloc.close();
    });
  });

  group('PR #15 Follow-Up Regression Tests', () {
    test(
        'Fix 1: Two identical schedules on legacy schema remain two distinct server rows even when first insert response is lost and retried',
        () async {
      remote.legacySchemaErrorCode = 'PGRST204';
      bool offline = true;
      final service = buildService(
        isOfflineProvider: () => offline,
        localUtcOffsetOverride: const Duration(hours: 7),
      );

      // Schedule 1 (06:30) and Schedule 2 (16:00) on the same day with identical name & notes
      final id1 = await service.addSchedule(
        namaTanaman: 'Siram Padi',
        tanggalTanam: service.fromLocalWallTime(2026, 10, 22, 6, 30),
        catatan: 'Rutin',
      );
      final id2 = await service.addSchedule(
        namaTanaman: 'Siram Padi',
        tanggalTanam: service.fromLocalWallTime(2026, 10, 22, 16, 0),
        catatan: 'Rutin',
      );

      // First sync: first legacy insert succeeds on server but response is lost (network error)
      offline = false;
      remote.failNextInsertLegacyAfterInsert = true;
      await service.syncPendingSchedules();

      // Server has 1 row (for id1), local id1 has push_attempted=true, cloud_id=null
      expect(remote.rows.length, 1);
      final firstCloudId = remote.rows.first['id'] as int;
      expect(scheduleBox.get(id1)['push_attempted'], isTrue);
      expect(scheduleBox.get(id1)['cloud_id'], isNull);
      expect(scheduleBox.get(id2)['push_attempted'], isFalse);

      // Second sync (retry):
      // - id1 (push_attempted==true) adopts unbound firstCloudId without duplicating
      // - id2 (push_attempted==false) inserts a NEW row instead of collapsing into firstCloudId
      await service.syncPendingSchedules();

      expect(remote.rows.length, 2);
      final cloudId1 = scheduleBox.get(id1)['cloud_id'] as int;
      final cloudId2 = scheduleBox.get(id2)['cloud_id'] as int;
      expect(cloudId1, firstCloudId);
      expect(cloudId2, isNot(cloudId1));

      // Also verify retry of a third identical schedule skips already-bound cloudIds
      final id3 = await service.addSchedule(
        namaTanaman: 'Siram Padi',
        tanggalTanam: service.fromLocalWallTime(2026, 10, 22, 18, 0),
        catatan: 'Rutin',
      );
      remote.failNextInsertLegacyAfterInsert = true;
      await service.syncPendingSchedules();
      expect(remote.rows.length, 3);
      await service.syncPendingSchedules();
      expect(remote.rows.length, 3);
      final cloudId3 = scheduleBox.get(id3)['cloud_id'] as int;
      expect({cloudId1, cloudId2, cloudId3}.length, 3);

      // Deleting id1 must NOT delete id2 or id3
      await service.deleteSchedule(id1);
      await service.syncPendingSchedules();
      expect(remote.rows.length, 2);
      expect(scheduleBox.get(id1), isNull);
      expect(scheduleBox.get(id2), isNotNull);
      expect(scheduleBox.get(id3), isNotNull);
    });

    test(
        'Fix 2: User edit and delete happening mid-_applyServerPull are not overwritten and trigger rerun',
        () async {
      final spyBox = _HookedBox(scheduleBox);
      final service = PlantingScheduleService(
        box: spyBox,
        settingsBox: settingsBox,
        remoteDataSource: remote,
        userIdProvider: () => 'user-A',
        isOfflineProvider: () => false,
      );

      // Seed 3 synced entries locally:
      // - key 1 (cloud_id 901): updated on server (triggers first _box.put in _applyServerPull)
      // - key 2 (cloud_id 902): user edits mid-pull right when key 1 is written
      // - key 3 (cloud_id 903): missing on server (scheduled for prune), user edits mid-pull
      await scheduleBox.put(1, {
        'nama_tanaman': 'Row 1 Old',
        'tanggal_tanam': '2026-10-15T01:00:00.000Z',
        'client_id': 'cid-901',
        'owner_user_id': 'user-A',
        'cloud_id': 901,
        'sync_state': 'synced',
        'is_synced': true,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': null,
        'local_rev': 1,
        'push_attempted': true,
      });
      await scheduleBox.put(2, {
        'nama_tanaman': 'Row 2 Old',
        'tanggal_tanam': '2026-10-16T01:00:00.000Z',
        'client_id': 'cid-902',
        'owner_user_id': 'user-A',
        'cloud_id': 902,
        'sync_state': 'synced',
        'is_synced': true,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': null,
        'local_rev': 1,
        'push_attempted': true,
      });
      await scheduleBox.put(3, {
        'nama_tanaman': 'Row 3 Old',
        'tanggal_tanam': '2026-10-17T01:00:00.000Z',
        'client_id': 'cid-903',
        'owner_user_id': 'user-A',
        'cloud_id': 903,
        'sync_state': 'synced',
        'is_synced': true,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': null,
        'local_rev': 1,
        'push_attempted': true,
      });

      remote.rows.addAll([
        {
          'id': 901,
          'user_id': 'user-A',
          'plant_name': 'Row 1 From Server',
          'planting_date': '2026-10-15',
          'scheduled_at': '2026-10-15T01:00:00.000Z',
          'client_id': 'cid-901',
          'updated_at': '2026-10-02T00:00:00.000Z',
        },
        {
          'id': 902,
          'user_id': 'user-A',
          'plant_name': 'Row 2 Stale Server',
          'planting_date': '2026-10-16',
          'scheduled_at': '2026-10-16T01:00:00.000Z',
          'client_id': 'cid-902',
          'updated_at': '2026-10-02T00:00:00.000Z',
        },
        // 903 is intentionally absent on server
      ]);

      bool midPullMutated = false;
      spyBox.onAfterPut = (dynamic key) async {
        if (key == 1 && !midPullMutated) {
          midPullMutated = true;
          // Mid-_applyServerPull: user edits key 2 and deletes key 3
          await scheduleBox.put(2, {
            ...Map<String, dynamic>.from(scheduleBox.get(2) as Map),
            'nama_tanaman': 'Row 2 Edited Mid-Pull',
            'sync_state': 'pending_upsert',
            'is_synced': false,
            'local_rev': 2,
            'updated_at': '2026-10-05T00:00:00.000Z',
          });
          await scheduleBox.put(3, {
            ...Map<String, dynamic>.from(scheduleBox.get(3) as Map),
            'sync_state': 'pending_delete',
            'is_synced': false,
            'local_rev': 2,
            'deleted_at': '2026-10-05T00:00:00.000Z',
          });
        }
      };

      await service.syncPendingSchedules();

      // Rerun must have occurred (fetchPage called >= 2 times)
      expect(remote.fetchPageCalls, greaterThanOrEqualTo(2));
      // Key 2's mid-pull edit must NOT have been overwritten and must be pushed to server
      expect(scheduleBox.get(2)['nama_tanaman'], 'Row 2 Edited Mid-Pull');
      expect(
        remote.rows.firstWhere((r) => r['id'] == 902)['plant_name'],
        'Row 2 Edited Mid-Pull',
      );
      // Key 3's pending_delete was processed cleanly on rerun
      expect(scheduleBox.get(3), isNull);
    });

    test(
        'Fix 3: Deleting schedule #2 while schedule #1 is being pushed does NOT push or resurrect schedule #2 (and delete loop re-reads fresh state)',
        () async {
      bool offline = true;
      final service = buildService(isOfflineProvider: () => offline);

      final id1 = await service.addSchedule(
        namaTanaman: 'Jadwal 1',
        tanggalTanam: DateTime.utc(2026, 10, 20, 1, 0),
      );
      final id2 = await service.addSchedule(
        namaTanaman: 'Jadwal 2',
        tanggalTanam: DateTime.utc(2026, 10, 21, 1, 0),
      );

      // While schedule #1 is being pushed, user deletes schedule #2
      bool deletedSecond = false;
      remote.onUpsertDelay = () async {
        if (!deletedSecond) {
          deletedSecond = true;
          await service.deleteSchedule(id2);
        }
      };

      offline = false;
      await service.syncPendingSchedules();

      // Only schedule #1 should exist on server and in Hive; schedule #2 must NOT be pushed or resurrected
      expect(remote.upsertCalls, 1);
      expect(remote.rows.length, 1);
      expect(remote.rows.first['plant_name'], 'Jadwal 1');
      expect(scheduleBox.get(id1), isNotNull);
      expect(scheduleBox.get(id2), isNull);

      // Now test delete loop fresh re-read: seed two pending_delete entries,
      // and while deleting #1, change #2 back to pending_upsert (no longer pending_delete)
      await scheduleBox.put(50, {
        'nama_tanaman': 'Del 1',
        'tanggal_tanam': '2026-10-25T01:00:00.000Z',
        'client_id': 'cid-del-1',
        'owner_user_id': 'user-A',
        'cloud_id': 950,
        'sync_state': 'pending_delete',
        'is_synced': false,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': '2026-10-01T00:00:00.000Z',
        'local_rev': 2,
        'push_attempted': true,
      });
      await scheduleBox.put(51, {
        'nama_tanaman': 'Del 2',
        'tanggal_tanam': '2026-10-26T01:00:00.000Z',
        'client_id': 'cid-del-2',
        'owner_user_id': 'user-A',
        'cloud_id': 951,
        'sync_state': 'pending_delete',
        'is_synced': false,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': '2026-10-01T00:00:00.000Z',
        'local_rev': 2,
        'push_attempted': true,
      });
      remote.rows.addAll([
        {
          'id': 950,
          'user_id': 'user-A',
          'plant_name': 'Del 1',
          'planting_date': '2026-10-25',
          'scheduled_at': '2026-10-25T01:00:00.000Z',
          'client_id': 'cid-del-1',
          'updated_at': '2026-10-01T00:00:00.000Z',
        },
        {
          'id': 951,
          'user_id': 'user-A',
          'plant_name': 'Del 2',
          'planting_date': '2026-10-26',
          'scheduled_at': '2026-10-26T01:00:00.000Z',
          'client_id': 'cid-del-2',
          'updated_at': '2026-10-01T00:00:00.000Z',
        },
      ]);

      remote.onUpsertDelay = null;
      bool restoredSecond = false;
      remote.onDeleteDelay = () async {
        if (!restoredSecond) {
          restoredSecond = true;
          await scheduleBox.put(51, {
            ...Map<String, dynamic>.from(scheduleBox.get(51) as Map),
            'sync_state': 'pending_upsert',
            'deleted_at': null,
            'local_rev': 3,
          });
        }
      };

      await service.syncPendingSchedules();

      // Only 950 was deleted; 951 was NOT deleted because delete loop re-read fresh state
      expect(remote.deleteByCloudIdCalls, 1);
      expect(remote.rows.any((r) => r['id'] == 950), isFalse);
      expect(remote.rows.any((r) => r['id'] == 951), isTrue);
      expect(scheduleBox.get(50), isNull);
      expect(scheduleBox.get(51), isNotNull);
    });

    test(
        'Minor Fix 1: updateSchedule and deleteSchedule reject owned entries when activeUserId == null',
        () async {
      await scheduleBox.put(10, {
        'nama_tanaman': 'Milik User A',
        'tanggal_tanam': '2026-10-20T01:00:00.000Z',
        'client_id': 'cid-owned-10',
        'owner_user_id': 'user-A',
        'cloud_id': null,
        'sync_state': 'pending_upsert',
        'is_synced': false,
        'updated_at': '2026-10-01T00:00:00.000Z',
        'deleted_at': null,
        'local_rev': 1,
        'push_attempted': false,
      });

      final loggedOutService = buildService(
        userIdProvider: () => null,
        isOfflineProvider: () => true,
      );

      await expectLater(
        loggedOutService.updateSchedule(
          id: 10,
          namaTanaman: 'Coba Ubah',
          tanggalTanam: DateTime.utc(2026, 10, 21, 1, 0),
        ),
        throwsStateError,
      );
      expect(scheduleBox.get(10)['nama_tanaman'], 'Milik User A');

      await loggedOutService.deleteSchedule(10);
      expect(scheduleBox.get(10), isNotNull);
      expect(scheduleBox.get(10)['sync_state'], 'pending_upsert');
    });

    test(
        'Round 2 Fix 1: Logout + re-login while fetchPage hangs pulls new session schedules & reminders before and after stale Completer resolves',
        () async {
      String? currentUser = 'user-A';
      final fixedNow = DateTime(2026, 10, 1, 8, 0);
      final futureScheduleUtc = DateTime.utc(2026, 10, 20, 2, 0);

      final pendingNotifications = <PendingNotificationInfo>[];
      final scheduler = NotificationScheduler.forTesting(
        settingsProvider: () => const NotificationSettings(
          reminder1DayBefore: true,
          reminder1HourBefore: true,
          reminderAtTime: true,
        ),
        getPendingNotifications: () async =>
            List<PendingNotificationInfo>.from(pendingNotifications),
        scheduleNotification: ({
          required int id,
          required String title,
          required String body,
          required DateTime scheduledDate,
        }) async {
          pendingNotifications.removeWhere((n) => n.id == id);
          pendingNotifications.add(
            PendingNotificationInfo(
              id: id,
              title: title,
              body: body,
              payload: 'calendar',
            ),
          );
        },
        cancelNotification: (id) async {
          pendingNotifications.removeWhere((n) => n.id == id);
        },
        nowProvider: () => fixedNow,
      );

      final service = buildService(
        userIdProvider: () => currentUser,
        isOfflineProvider: () => false,
      );
      final repo = CalendarRepository(
        scheduleService: service,
        notificationScheduler: scheduler,
      );

      // Seed initial server row that the stale sync would try to pull
      remote.rows.add({
        'id': 701,
        'user_id': 'user-A',
        'plant_name': 'Padi Sesi Lama',
        'planting_date': '2026-10-20',
        'scheduled_at': futureScheduleUtc.toIso8601String(),
        'notes': null,
        'client_id': 'cid-stale-701',
        'updated_at': '2026-10-01T00:00:00.000Z',
      });

      final staleFetchStarted = Completer<void>();
      final staleFetchCompleter = Completer<void>();
      remote.onFetchPageDelay = () async {
        if (!staleFetchStarted.isCompleted) {
          staleFetchStarted.complete();
          await staleFetchCompleter.future;
        }
      };

      // Start sync in session 1 and wait until fetchPage hangs
      final staleSyncFuture = repo.syncPendingSchedules();
      await staleFetchStarted.future;

      // Logout (invalidates active sync & clears local schedules/reminders)
      await repo.clearSchedulesForLogout(userId: 'user-A');
      currentUser = null;
      expect(pendingNotifications, isEmpty);

      // Server state for new session
      remote.rows
        ..clear()
        ..add({
          'id': 702,
          'user_id': 'user-A',
          'plant_name': 'Jagung Sesi Baru',
          'planting_date': '2026-10-20',
          'scheduled_at': futureScheduleUtc.toIso8601String(),
          'notes': null,
          'client_id': 'cid-new-702',
          'updated_at': '2026-10-02T00:00:00.000Z',
        });

      // Re-login and sync BEFORE stale Completer resolves
      currentUser = 'user-A';
      await repo.syncPendingSchedules();

      // Verify BEFORE stale Completer resolves
      final beforeSchedules = await repo.fetchSchedules();
      expect(beforeSchedules.length, 1);
      expect(beforeSchedules.first['nama_tanaman'], 'Jagung Sesi Baru');
      expect(beforeSchedules.first['cloud_id'], 702);
      final localId = beforeSchedules.first['id'] as int;
      final expectedReminderIds = [
        100000 + localId * 10 + 0,
        100000 + localId * 10 + 1,
        100000 + localId * 10 + 2,
      ];
      expect(
        pendingNotifications.map((n) => n.id).toList(),
        containsAll(expectedReminderIds),
      );
      expect(service.isUsingLegacySchema, isFalse);
      final fetchCallsBeforeStaleResolve = remote.fetchPageCalls;
      expect(fetchCallsBeforeStaleResolve, 2);

      // Now let the stale fetchPage complete
      staleFetchCompleter.complete();
      await staleSyncFuture;
      await Future<void>.delayed(Duration.zero);

      // Verify AFTER stale Completer resolves: no corruption, no duplicate, no extra rerun
      final afterSchedules = await repo.fetchSchedules();
      expect(afterSchedules.length, 1);
      expect(afterSchedules.first['nama_tanaman'], 'Jagung Sesi Baru');
      expect(afterSchedules.first['cloud_id'], 702);
      expect(
        pendingNotifications.map((n) => n.id).toList(),
        containsAll(expectedReminderIds),
      );
      expect(pendingNotifications.length, 3);
      expect(service.isUsingLegacySchema, isFalse);
      expect(remote.fetchPageCalls, fetchCallsBeforeStaleResolve);
    });

    test(
        'Round 2 Fix 1b: Stale loop encountering legacy schema error after invalidation does NOT mutate _useLegacySchemaForSession',
        () async {
      final service = buildService(isOfflineProvider: () => false);
      await service.addSchedule(
        namaTanaman: 'Padi Stale Legacy',
        tanggalTanam: DateTime.utc(2026, 10, 20, 1, 0),
      );

      final upsertStarted = Completer<void>();
      final upsertRelease = Completer<void>();
      remote.legacySchemaErrorCode = 'PGRST204';
      remote.onUpsertDelay = () async {
        if (!upsertStarted.isCompleted) {
          upsertStarted.complete();
          await upsertRelease.future;
        }
      };

      final staleSync = service.syncPendingSchedules();
      await upsertStarted.future;

      // Invalidate active sync while upsertModern is in flight
      service.invalidateActiveSync();

      // Release stale upsert which will throw PGRST204
      upsertRelease.complete();
      await staleSync;

      // Stale loop must NOT have mutated _useLegacySchemaForSession or called insertLegacy
      expect(service.isUsingLegacySchema, isFalse);
      expect(remote.insertLegacyCalls, 0);
    });

    test(
        'Round 2 Fix 2: Account switch without manual logout while fetchPage hangs pulls user B schedules & reminders before and after user A Completer resolves',
        () async {
      String? currentUser = 'user-A';
      final fixedNow = DateTime(2026, 10, 1, 8, 0);
      final futureScheduleUtc = DateTime.utc(2026, 10, 22, 2, 0);

      final pendingNotifications = <PendingNotificationInfo>[];
      final scheduler = NotificationScheduler.forTesting(
        settingsProvider: () => const NotificationSettings(
          reminder1DayBefore: true,
          reminder1HourBefore: true,
          reminderAtTime: true,
        ),
        getPendingNotifications: () async =>
            List<PendingNotificationInfo>.from(pendingNotifications),
        scheduleNotification: ({
          required int id,
          required String title,
          required String body,
          required DateTime scheduledDate,
        }) async {
          pendingNotifications.removeWhere((n) => n.id == id);
          pendingNotifications.add(
            PendingNotificationInfo(
              id: id,
              title: title,
              body: body,
              payload: 'calendar',
            ),
          );
        },
        cancelNotification: (id) async {
          pendingNotifications.removeWhere((n) => n.id == id);
        },
        nowProvider: () => fixedNow,
      );

      final service = buildService(
        userIdProvider: () => currentUser,
        isOfflineProvider: () => false,
      );
      final repo = CalendarRepository(
        scheduleService: service,
        notificationScheduler: scheduler,
      );

      remote.rows.addAll([
        {
          'id': 801,
          'user_id': 'user-A',
          'plant_name': 'Padi User A',
          'planting_date': '2026-10-22',
          'scheduled_at': futureScheduleUtc.toIso8601String(),
          'notes': null,
          'client_id': 'cid-user-a-801',
          'updated_at': '2026-10-01T00:00:00.000Z',
        },
        {
          'id': 802,
          'user_id': 'user-B',
          'plant_name': 'Cabai User B',
          'planting_date': '2026-10-22',
          'scheduled_at': futureScheduleUtc.toIso8601String(),
          'notes': null,
          'client_id': 'cid-user-b-802',
          'updated_at': '2026-10-02T00:00:00.000Z',
        },
      ]);

      final userAFetchStarted = Completer<void>();
      final userAFetchCompleter = Completer<void>();
      remote.onFetchPageDelay = () async {
        if (!userAFetchStarted.isCompleted) {
          userAFetchStarted.complete();
          await userAFetchCompleter.future;
        }
      };

      // User A starts sync and hangs in fetchPage
      final userASyncFuture = repo.syncPendingSchedules();
      await userAFetchStarted.future;

      // Switch directly to user B WITHOUT manual logout / invalidateActiveSync
      currentUser = 'user-B';

      // Trigger sync for user B BEFORE user A's Completer completes
      await repo.syncPendingSchedules();

      // Verify BEFORE user A's Completer resolves
      final userBSchedulesBefore = await repo.fetchSchedules();
      expect(userBSchedulesBefore.length, 1);
      expect(userBSchedulesBefore.first['nama_tanaman'], 'Cabai User B');
      expect(userBSchedulesBefore.first['owner_user_id'], 'user-B');
      expect(userBSchedulesBefore.first['cloud_id'], 802);
      final userBLocalId = userBSchedulesBefore.first['id'] as int;
      final expectedUserBReminderIds = [
        100000 + userBLocalId * 10 + 0,
        100000 + userBLocalId * 10 + 1,
        100000 + userBLocalId * 10 + 2,
      ];
      expect(
        pendingNotifications.map((n) => n.id).toList(),
        containsAll(expectedUserBReminderIds),
      );
      expect(pendingNotifications.length, 3);

      // Now let user A's stale Completer resolve
      userAFetchCompleter.complete();
      await userASyncFuture;
      await Future<void>.delayed(Duration.zero);

      // Verify AFTER user A's Completer resolves:
      // 1. User B's schedules & reminders remain intact
      final userBSchedulesAfter = await repo.fetchSchedules();
      expect(userBSchedulesAfter.length, 1);
      expect(userBSchedulesAfter.first['nama_tanaman'], 'Cabai User B');
      expect(userBSchedulesAfter.first['owner_user_id'], 'user-B');
      expect(
        pendingNotifications.map((n) => n.id).toList(),
        containsAll(expectedUserBReminderIds),
      );
      expect(pendingNotifications.length, 3);

      // 2. Stale user A pull did NOT write any user-A rows into Hive
      final allHiveMaps = scheduleBox.values.whereType<Map>().toList();
      expect(allHiveMaps.length, 1);
      expect(allHiveMaps.first['owner_user_id'], 'user-B');
      expect(
        allHiveMaps.any((m) => m['nama_tanaman'] == 'Padi User A'),
        isFalse,
      );
    });

    test(
        'Round 2 Minor Fix 1: Entry flipping to pending_delete before upsert push triggers rerun so delete is pushed',
        () async {
      bool offline = true;
      final service = buildService(isOfflineProvider: () => offline);

      // Entry #1: new unsynced schedule (pending_upsert, cloud_id == null)
      final id1 = await service.addSchedule(
        namaTanaman: 'Jadwal Upsert 1',
        tanggalTanam: DateTime.utc(2026, 10, 20, 1, 0),
      );

      // Entry #2: existing synced schedule edited offline (pending_upsert, cloud_id == 960)
      await scheduleBox.put(60, {
        'nama_tanaman': 'Jadwal Upsert 2 Edited',
        'tanggal_tanam': '2026-10-21T01:00:00.000Z',
        'client_id': 'cid-960',
        'owner_user_id': 'user-A',
        'cloud_id': 960,
        'sync_state': 'pending_upsert',
        'is_synced': false,
        'updated_at': '2026-10-05T00:00:00.000Z',
        'deleted_at': null,
        'local_rev': 2,
        'push_attempted': true,
      });
      remote.rows.add({
        'id': 960,
        'user_id': 'user-A',
        'plant_name': 'Jadwal Upsert 2 Server',
        'planting_date': '2026-10-21',
        'scheduled_at': '2026-10-21T01:00:00.000Z',
        'notes': null,
        'client_id': 'cid-960',
        'updated_at': '2026-10-01T00:00:00.000Z',
      });

      // While Entry #1 is being pushed, user deletes Entry #2 -> flips to pending_delete tombstone
      bool deletedSecond = false;
      remote.onUpsertDelay = () async {
        if (!deletedSecond) {
          deletedSecond = true;
          await service.deleteSchedule(60);
          expect(scheduleBox.get(60)['sync_state'], 'pending_delete');
        }
      };

      offline = false;
      await service.syncPendingSchedules();

      // Entry #1 was pushed; Entry #2 was NOT updated, and rerun pushed its delete to server!
      expect(remote.upsertCalls, 1);
      expect(remote.updateCalls, 0);
      expect(remote.deleteByCloudIdCalls, 1);
      expect(remote.rows.any((r) => r['id'] == 960), isFalse);
      expect(scheduleBox.get(id1)['sync_state'], 'synced');
      expect(scheduleBox.get(60), isNull);
    });

    test(
        'Round 2 Minor Fix 2: Background sync errors in CalendarRepository are caught without unhandled async exceptions',
        () async {
      final errors = <Object>[];
      await runZonedGuarded(() async {
        final throwingService = _ThrowingSyncPlantingScheduleService();
        final repo = CalendarRepository(scheduleService: throwingService);

        final id = await repo.addSchedule(
          namaTanaman: 'Padi Test Error',
          tanggalTanam: DateTime.utc(2026, 10, 20, 1, 0),
        );
        await repo.updateSchedule(
          id: id,
          namaTanaman: 'Padi Test Error Updated',
          tanggalTanam: DateTime.utc(2026, 10, 21, 1, 0),
        );
        await repo.deleteSchedule(id);

        // Flush microtasks/event queue to allow unawaited futures to settle
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(throwingService.syncAttempts, 3);
      }, (error, stack) {
        errors.add(error);
      });

      expect(errors, isEmpty);
    });
  });
}

class _ThrowingSyncPlantingScheduleService implements PlantingScheduleService {
  int syncAttempts = 0;

  @override
  bool get isOnline => true;

  @override
  int get syncEpoch => 0;

  @override
  Future<List<Map<String, dynamic>>> fetchSchedules() async => const [];

  @override
  List<int> getKnownScheduleIds({String? userId}) => const [];

  @override
  Future<int> addSchedule({
    required String namaTanaman,
    required DateTime tanggalTanam,
    String? catatan,
  }) async =>
      1;

  @override
  Future<void> updateSchedule({
    required int id,
    required String namaTanaman,
    required DateTime tanggalTanam,
    String? catatan,
  }) async {}

  @override
  Future<void> deleteSchedule(int id) async {}

  @override
  Future<int> syncPendingSchedules() async {
    syncAttempts++;
    throw StateError('Simulated background sync failure');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Thin Box wrapper to inject deterministic mid-pull mutations in tests.
class _HookedBox implements Box {
  final Box _inner;
  Future<void> Function(dynamic key)? onAfterPut;

  _HookedBox(this._inner);

  @override
  Future<void> put(dynamic key, dynamic value) async {
    await _inner.put(key, value);
    if (onAfterPut != null) {
      await onAfterPut!(key);
    }
  }

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Future<int> add(dynamic value) => _inner.add(value);

  @override
  Future<void> delete(dynamic key) => _inner.delete(key);

  @override
  Map<dynamic, dynamic> toMap() => _inner.toMap();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
