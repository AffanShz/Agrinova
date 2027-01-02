import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/widgets/storage_recovery_app.dart';

class _TestSecureStorage extends FlutterSecureStorage {
  final Map<String, String> store = {};
  int readCalls = 0;
  int writeCalls = 0;
  int deleteCalls = 0;
  bool failAllReads = false;

  _TestSecureStorage({Map<String, String>? initial}) {
    if (initial != null) {
      store.addAll(initial);
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    readCalls++;
    if (failAllReads) {
      throw PlatformException(
        code: 'KEYSTORE_UNAVAILABLE',
        message: 'Android Keystore temporarily unavailable',
      );
    }
    return store[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writeCalls++;
    if (value == null) {
      store.remove(key);
    } else {
      store[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    deleteCalls++;
    store.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory isolatedDir;

  setUp(() {
    isolatedDir = Directory.systemTemp.createTempSync('recovery_app_test_');
  });

  tearDown(() async {
    try {
      await Hive.close();
      if (isolatedDir.existsSync()) {
        isolatedDir.deleteSync(recursive: true);
      }
    } catch (_) {}
  });

  testWidgets(
    'Repeated Keystore failure shows Indonesian recovery screen with Coba Lagi and retry succeeds with data intact',
    (tester) async {
      final key = Hive.generateSecureKey();
      final keyEncoded = base64UrlEncode(key);
      final fakeStorage = _TestSecureStorage(
        initial: {'hive_encryption_key': keyEncoded},
      );

      Object? startupError;
      await tester.runAsync(() async {
        // Seed local data first
        await CacheService.initForTesting(
          path: isolatedDir.path,
          secureStorage: fakeStorage,
        );
        await CacheService().saveUserProfile(name: 'Bu Aminah');
        await Hive.box('plantingSchedule').put(5, {'plant_name': 'Jagung Manis'});
        await Hive.close();

        // Simulate repeated Keystore failure (3 attempts)
        fakeStorage.failAllReads = true;
        try {
          await CacheService.initForTesting(
            path: isolatedDir.path,
            secureStorage: fakeStorage,
            maxKeyReadAttempts: 3,
            retryDelay: Duration.zero,
          );
        } catch (e) {
          startupError = e;
        }
      });

      expect(startupError, isA<PlatformException>());
      expect(fakeStorage.deleteCalls, 0);

      Completer<void>? activeRetry;

      // Render self-contained StorageRecoveryApp
      await tester.pumpWidget(
        StorageRecoveryApp(
          initialError: startupError!,
          onRetry: () async {
            final completer = Completer<void>();
            activeRetry = completer;
            Object? caught;
            try {
              await tester.runAsync(() async {
                try {
                  await CacheService.initForTesting(
                    path: isolatedDir.path,
                    secureStorage: fakeStorage,
                    maxKeyReadAttempts: 3,
                    retryDelay: Duration.zero,
                  );
                } catch (e) {
                  caught = e;
                }
              });
              if (caught != null) {
                throw caught!;
              }
            } finally {
              completer.complete();
            }
          },
          onResetLocalData: () async {
            await tester.runAsync(
              () => CacheService.resetLocalDataAndReinit(
                path: isolatedDir.path,
                secureStorage: fakeStorage,
                retryDelay: Duration.zero,
              ),
            );
          },
          appBuilder: () => MaterialApp(
            home: Scaffold(
              body: Text(
                'Normal: ${CacheService().getUserProfile()['name']} - '
                '${(Hive.box('plantingSchedule').get(5) as Map)['plant_name']}',
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Shows Indonesian recovery message + Coba Lagi, and does NOT show Reset Data Lokal
      expect(find.text('Gagal Membuka Penyimpanan Aman'), findsOneWidget);
      expect(find.text('Coba Lagi'), findsOneWidget);
      expect(find.text('Reset Data Lokal'), findsNothing);

      // Retry while Keystore is still failing -> stays on recovery screen without deleting data
      await tester.tap(find.text('Coba Lagi'));
      await tester.pump();
      await activeRetry!.future;
      await tester.pumpAndSettle();

      expect(find.text('Gagal Membuka Penyimpanan Aman'), findsOneWidget);
      expect(fakeStorage.deleteCalls, 0);
      expect(fakeStorage.store['hive_encryption_key'], keyEncoded);

      // Keystore recovers -> tapping Coba Lagi transitions into normal app with data intact
      fakeStorage.failAllReads = false;
      await tester.tap(find.text('Coba Lagi'));
      await tester.pump();
      await activeRetry!.future;
      await tester.pumpAndSettle();

      expect(find.text('Normal: Bu Aminah - Jagung Manis'), findsOneWidget);
      expect(fakeStorage.deleteCalls, 0);
      expect(fakeStorage.store['hive_encryption_key'], keyEncoded);

      await tester.runAsync(() => Hive.close());
    },
  );

  testWidgets(
    'Existing box files without key show Coba Lagi and Reset Data Lokal, and only reset after explicit confirmation',
    (tester) async {
      final key = Hive.generateSecureKey();
      final fakeStorage = _TestSecureStorage(
        initial: {'hive_encryption_key': base64UrlEncode(key)},
      );

      late File scheduleFile;
      late List<int> originalBytes;
      Object? startupError;

      await tester.runAsync(() async {
        // Seed encrypted boxes on disk
        await CacheService.initForTesting(
          path: isolatedDir.path,
          secureStorage: fakeStorage,
        );
        await Hive.box('plantingSchedule').put(1, {'plant_name': 'Cabai Merah'});
        await Hive.close();

        // Remove key from secure storage while .hive files remain on disk
        fakeStorage.store.remove('hive_encryption_key');
        fakeStorage.writeCalls = 0;
        fakeStorage.deleteCalls = 0;

        scheduleFile = File('${isolatedDir.path}/plantingschedule.hive');
        originalBytes = scheduleFile.readAsBytesSync();

        try {
          await CacheService.initForTesting(
            path: isolatedDir.path,
            secureStorage: fakeStorage,
            maxKeyReadAttempts: 3,
            retryDelay: Duration.zero,
          );
        } catch (e) {
          startupError = e;
        }
      });

      expect(startupError, isA<CacheEncryptionKeyMissingException>());
      expect(fakeStorage.writeCalls, 0);
      expect(scheduleFile.existsSync(), isTrue);

      Completer<void>? activeReset;

      await tester.pumpWidget(
        StorageRecoveryApp(
          initialError: startupError!,
          onRetry: () async {
            await tester.runAsync(
              () => CacheService.initForTesting(
                path: isolatedDir.path,
                secureStorage: fakeStorage,
                maxKeyReadAttempts: 3,
                retryDelay: Duration.zero,
              ),
            );
          },
          onResetLocalData: () async {
            final completer = Completer<void>();
            activeReset = completer;
            try {
              await tester.runAsync(
                () => CacheService.resetLocalDataAndReinit(
                  path: isolatedDir.path,
                  secureStorage: fakeStorage,
                  retryDelay: Duration.zero,
                ),
              );
            } finally {
              completer.complete();
            }
          },
          appBuilder: () => const MaterialApp(
            home: Scaffold(body: Text('Aplikasi Normal Setelah Reset')),
          ),
        ),
      );
      await tester.pump();

      // Both Coba Lagi and Reset Data Lokal are shown
      expect(find.text('Kunci Penyimpanan Tidak Ditemukan'), findsOneWidget);
      expect(find.text('Coba Lagi'), findsOneWidget);
      expect(find.text('Reset Data Lokal'), findsOneWidget);

      // Tap Reset Data Lokal -> Cancel ('Batal') -> data and storage untouched
      await tester.tap(find.text('Reset Data Lokal'));
      await tester.pumpAndSettle();
      expect(find.text('Reset Data Lokal?'), findsOneWidget);
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();

      expect(find.text('Kunci Penyimpanan Tidak Ditemukan'), findsOneWidget);
      expect(fakeStorage.writeCalls, 0);
      expect(scheduleFile.existsSync(), isTrue);
      expect(scheduleFile.readAsBytesSync(), originalBytes);

      // Tap Reset Data Lokal -> Confirm ('Ya, Reset Data') -> resets & transitions to normal app
      await tester.tap(find.text('Reset Data Lokal'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ya, Reset Data'));
      await tester.pump();
      await activeReset!.future;
      await tester.pumpAndSettle();

      expect(find.text('Aplikasi Normal Setelah Reset'), findsOneWidget);
      expect(fakeStorage.writeCalls, 1);
      expect(fakeStorage.store['hive_encryption_key'], isNotNull);
      expect(Hive.box('plantingSchedule').isEmpty, isTrue);

      await tester.runAsync(() => Hive.close());
    },
  );
}
