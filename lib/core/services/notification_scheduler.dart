// lib/core/services/notification_scheduler.dart

import 'package:flutter/foundation.dart';
import 'package:agrinova/core/services/notification_service.dart';
import 'package:agrinova/core/services/cache_service.dart';
import 'package:agrinova/data/models/notification_settings.dart';
import 'package:agrinova/utils/weather_utils.dart';
import 'package:agrinova/core/services/app_logger.dart';

/// Metadata ringkas dari pending notification untuk verifikasi kepemilikan fitur.
class PendingNotificationInfo {
  final int id;
  final String? title;
  final String? body;
  final String? payload;

  const PendingNotificationInfo({
    required this.id,
    this.title,
    this.body,
    this.payload,
  });
}

/// Service untuk mengatur semua jadwal dan logic notifikasi cerdas
class NotificationScheduler {
  static final NotificationScheduler _instance =
      NotificationScheduler._internal();
  factory NotificationScheduler() => _instance;
  NotificationScheduler._internal()
      : _settingsProvider = null,
        _getPendingNotifications = null,
        _scheduleCallback = null,
        _cancelCallback = null,
        _nowProvider = null;

  @visibleForTesting
  NotificationScheduler.forTesting({
    required NotificationSettings Function() settingsProvider,
    Future<List<PendingNotificationInfo>> Function()? getPendingNotifications,
    Future<List<int>> Function()? getPendingIds,
    required Future<void> Function({
      required int id,
      required String title,
      required String body,
      required DateTime scheduledDate,
    }) scheduleNotification,
    required Future<void> Function(int id) cancelNotification,
    DateTime Function()? nowProvider,
  })  : _settingsProvider = settingsProvider,
        _getPendingNotifications = getPendingNotifications ??
            (getPendingIds != null
                ? () async => (await getPendingIds())
                    .map((id) => PendingNotificationInfo(id: id))
                    .toList()
                : null),
        _scheduleCallback = scheduleNotification,
        _cancelCallback = cancelNotification,
        _nowProvider = nowProvider;

  final NotificationService _notificationService = NotificationService();
  final CacheService _cacheService = CacheService();

  final NotificationSettings Function()? _settingsProvider;
  final Future<List<PendingNotificationInfo>> Function()?
      _getPendingNotifications;
  final Future<void> Function({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledDate,
  })? _scheduleCallback;
  final Future<void> Function(int id)? _cancelCallback;
  final DateTime Function()? _nowProvider;

  // Notification IDs (90000+ for system alerts to avoid collision with calendar IDs 100000+)
  static const int _homePlantInfoAlertId = 101;
  static const int _morningBriefingId = 90000;
  static const int _heavyRainAlertId = 90001;
  static const int _strongWindAlertId = 90002;
  static const int _thunderstormAlertId = 90003;
  static const int _smartWateringId = 90004;
  static const int _pestWarningId = 90005;

  static const int calendarNotificationIdBase = 100000;
  static const Set<int> _protectedSystemIds = {
    _homePlantInfoAlertId,
    _morningBriefingId,
    _heavyRainAlertId,
    _strongWindAlertId,
    _thunderstormAlertId,
    _smartWateringId,
    _pestWarningId,
    9999,
  };

  static const Set<String> _nonCalendarPayloads = {
    'rain_alert',
    'thunderstorm_alert',
    'wind_alert',
    'watering_reminder',
    'pest_warning',
    'test',
  };

  /// Verifikasi apakah notifikasi pending dengan ID legacy benar-benar milik pengingat kalender.
  @visibleForTesting
  static bool isCalendarReminderNotification(PendingNotificationInfo info) {
    if (_protectedSystemIds.contains(info.id)) return false;

    final payload = info.payload?.trim().toLowerCase() ?? '';
    if (payload.isNotEmpty) {
      if (_nonCalendarPayloads.contains(payload)) return false;
      if (payload.startsWith('calendar') ||
          payload.startsWith('planting_schedule')) {
        return true;
      }
    }

    final title = info.title?.trim().toLowerCase() ?? '';
    if (title.contains('pengingat besok') ||
        title.contains('1 jam lagi') ||
        title.contains('waktunya:') ||
        title.contains('waktunya kegiatan') ||
        title.contains('jadwal tanam')) {
      return true;
    }

    final body = info.body?.trim().toLowerCase() ?? '';
    if (body.contains('ada kegiatan:') ||
        body.contains('sekarang saatnya kegiatan') ||
        body.startsWith('besok:') ||
        body.endsWith('dalam 1 jam') ||
        body.startsWith('sekarang:')) {
      return true;
    }

    return false;
  }

  static int calendarNotificationId(int scheduleId, int slot) =>
      calendarNotificationIdBase + scheduleId * 10 + slot;

  static int legacyCalendarNotificationId(int scheduleId, int slot) =>
      scheduleId * 10 + slot;

  /// Get current notification settings
  NotificationSettings getSettings() {
    final provider = _settingsProvider;
    if (provider != null) return provider();
    return _cacheService.getNotificationSettings();
  }

  /// Save notification settings
  Future<void> saveSettings(NotificationSettings settings) async {
    await _cacheService.saveNotificationSettings(settings);
  }

  /// Schedule morning briefing notification
  Future<void> scheduleMorningBriefing() async {
    final settings = getSettings();
    if (!settings.morningBriefingEnabled) return;

    // Calculate next morning briefing time
    final now = DateTime.now();
    var scheduledDate = DateTime(
      now.year,
      now.month,
      now.day,
      settings.morningBriefingHour,
      settings.morningBriefingMinute,
    );

    // If time has passed today, schedule for tomorrow
    if (scheduledDate.isBefore(now)) {
      scheduledDate = scheduledDate.add(const Duration(days: 1));
    }

    // Get cached weather data for the briefing
    final weatherData = _cacheService.getCachedCurrentWeather();
    final forecast = _cacheService.getCachedForecast();

    String weatherDesc = 'Tidak ada data cuaca';
    String recommendation = 'Buka aplikasi untuk melihat cuaca terkini';
    double tempMin = 0;
    double tempMax = 0;

    if (weatherData != null) {
      final description = weatherData['weather']?[0]?['description'] ?? '';
      weatherDesc = WeatherUtils.translateWeather(description);
      tempMin = (weatherData['main']?['temp_min'] ?? 0).toDouble();
      tempMax = (weatherData['main']?['temp_max'] ?? 0).toDouble();

      final conditionId = weatherData['weather']?[0]?['id'] ?? 800;
      recommendation = WeatherUtils.getRecommendation(conditionId) ??
          'Selamat beraktivitas!';
    }

    // Check for rain in forecast
    bool willRain = false;
    if (forecast != null && forecast.isNotEmpty) {
      for (var item in forecast.take(8)) {
        // Check next 24 hours
        final id = item['weather']?[0]?['id'] ?? 800;
        if (id >= 200 && id < 700) {
          willRain = true;
          break;
        }
      }
    }

    final briefingBody = willRain
        ? '🌧️ $weatherDesc (${tempMin.round()}-${tempMax.round()}°C)\n⚠️ Diprediksi hujan hari ini!\n💡 $recommendation'
        : '☀️ $weatherDesc (${tempMin.round()}-${tempMax.round()}°C)\n💡 $recommendation';

    await _notificationService.scheduleNotification(
      id: _morningBriefingId,
      title: '🌤️ Selamat Pagi, Pak Tani!',
      body: briefingBody,
      scheduledDate: scheduledDate,
    );

    if (kDebugMode) {
      AppLogger().debug('Agrinova', 'Morning briefing scheduled for: $scheduledDate');
    }
  }

  /// Cancel morning briefing
  Future<void> cancelMorningBriefing() async {
    await _notificationService.cancelNotification(_morningBriefingId);
  }

  bool _isAlertOnCooldown(String alertType, {int cooldownHours = 3}) {
    final lastTime = _cacheService.getCachedData<int>('last_alert_$alertType');
    if (lastTime == null) return false;
    final elapsed = DateTime.now().millisecondsSinceEpoch - lastTime;
    return elapsed < (cooldownHours * 3600 * 1000);
  }

  void _recordAlertTime(String alertType) {
    _cacheService.saveCachedData('last_alert_$alertType', DateTime.now().millisecondsSinceEpoch);
  }

  /// Check weather conditions and trigger alerts if necessary
  Future<void> checkWeatherAlerts(Map<String, dynamic> weatherData) async {
    final settings = getSettings();
    if (settings.isQuietTime()) return;

    final conditionId = weatherData['weather']?[0]?['id'] ?? 800;
    final windSpeed = (weatherData['wind']?['speed'] ?? 0).toDouble();
    final cityName = weatherData['name'] ?? 'Lokasi Anda';

    // Heavy Rain Alert (500-531)
    if (settings.heavyRainAlertEnabled &&
        conditionId >= 500 &&
        conditionId < 532 &&
        !_isAlertOnCooldown('heavy_rain')) {
      final severity = conditionId >= 502 ? 'DERAS' : 'RINGAN';
      await _notificationService.showNotification(
        id: _heavyRainAlertId,
        title: '🌧️ PERINGATAN HUJAN $severity!',
        body:
            'Hujan terdeteksi di $cityName.\n💡 Segera lindungi tanaman dan siapkan drainase!',
        payload: 'rain_alert',
      );
      _recordAlertTime('heavy_rain');
    }

    // Thunderstorm Alert (200-232)
    if (settings.thunderstormAlertEnabled &&
        conditionId >= 200 &&
        conditionId < 233 &&
        !_isAlertOnCooldown('thunderstorm')) {
      await _notificationService.showNotification(
        id: _thunderstormAlertId,
        title: '⛈️ PERINGATAN PETIR!',
        body:
            'Hujan petir di $cityName.\n💡 Hindari kegiatan di luar ruangan dan tempat terbuka!',
        payload: 'thunderstorm_alert',
      );
      _recordAlertTime('thunderstorm');
    }

    // Strong Wind Alert (wind speed > 10 m/s)
    if (settings.strongWindAlertEnabled &&
        windSpeed > 10 &&
        !_isAlertOnCooldown('strong_wind')) {
      await _notificationService.showNotification(
        id: _strongWindAlertId,
        title: '💨 PERINGATAN ANGIN KENCANG!',
        body:
            'Angin ${windSpeed.toStringAsFixed(1)} m/s di $cityName.\n💡 Amankan tanaman dan peralatan!',
        payload: 'wind_alert',
      );
      _recordAlertTime('strong_wind');
    }
  }

  /// Check if watering is needed based on rain history
  Future<void> checkWateringNeeds() async {
    final settings = getSettings();
    if (!settings.smartWateringEnabled) return;
    if (settings.isQuietTime()) return;

    final lastRainDate = _cacheService.getLastRainDate();
    if (lastRainDate == null) return;

    final daysSinceRain = DateTime.now().difference(lastRainDate).inDays;

    // Alert if no rain for 2+ days
    if (daysSinceRain >= 2) {
      await _notificationService.showNotification(
        id: _smartWateringId,
        title: '💧 Pengingat Penyiraman',
        body:
            'Sudah $daysSinceRain hari tidak hujan.\n💡 Periksa kelembaban tanah dan siram jika diperlukan!',
        payload: 'watering_reminder',
      );
    }
  }

  /// Update last rain date when rain is detected
  Future<void> updateRainStatus(Map<String, dynamic> weatherData) async {
    final conditionId = weatherData['weather']?[0]?['id'] ?? 800;

    // Rain conditions: 200-622 (thunderstorm, drizzle, rain, snow)
    if (conditionId >= 200 && conditionId < 700) {
      await _cacheService.setLastRainDate(DateTime.now());
    }
  }

  /// Check pest risk based on weather conditions
  Future<void> checkPestRisk(Map<String, dynamic> weatherData) async {
    final settings = getSettings();
    if (!settings.pestWarningEnabled) return;
    if (settings.isQuietTime()) return;

    final humidity = (weatherData['main']?['humidity'] ?? 0).toInt();
    final temp = (weatherData['main']?['temp'] ?? 0).toDouble();
    final conditionId = weatherData['weather']?[0]?['id'] ?? 800;

    String? pestType;
    String? recommendation;

    // High humidity + warm = fungal diseases risk
    if (humidity > 80 && temp > 25) {
      pestType = 'Jamur & Penyakit Tanaman';
      recommendation =
          'Kelembaban tinggi meningkatkan risiko jamur.\n💡 Periksa daun dan siapkan fungisida!';
    }
    // After rain = caterpillar risk
    else if (conditionId >= 500 && conditionId < 600) {
      pestType = 'Ulat & Hama Setelah Hujan';
      recommendation =
          'Setelah hujan, ulat sering menyerang.\n💡 Periksa bagian bawah daun!';
    }
    // Hot & dry = wereng/planthopper risk
    else if (temp > 32 && humidity < 60) {
      pestType = 'Wereng & Hama Kering';
      recommendation =
          'Cuaca panas-kering meningkatkan risiko wereng.\n💡 Periksa batang padi!';
    }

    if (pestType != null && recommendation != null) {
      await _notificationService.showNotification(
        id: _pestWarningId,
        title: '🐛 Waspada $pestType!',
        body: recommendation,
        payload: 'pest_warning',
      );
    }
  }

  Future<List<PendingNotificationInfo>> _fetchPendingNotifications() async {
    final getPending = _getPendingNotifications;
    if (getPending != null) {
      return getPending();
    }
    try {
      final pending = await _notificationService.getPendingNotifications();
      return pending
          .map(
            (e) => PendingNotificationInfo(
              id: e.id,
              title: e.title,
              body: e.body,
              payload: e.payload,
            ),
          )
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _scheduleCalendarNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledDate,
  }) async {
    final scheduleCb = _scheduleCallback;
    if (scheduleCb != null) {
      await scheduleCb(
        id: id,
        title: title,
        body: body,
        scheduledDate: scheduledDate,
      );
      return;
    }
    await _notificationService.scheduleNotification(
      id: id,
      title: title,
      body: body,
      scheduledDate: scheduledDate,
    );
  }

  Future<void> _cancelCalendarNotification(int id) async {
    if (_protectedSystemIds.contains(id)) return;
    final cancelCb = _cancelCallback;
    if (cancelCb != null) {
      await cancelCb(id);
      return;
    }
    await _notificationService.cancelNotification(id);
  }

  DateTime _now() {
    final provider = _nowProvider;
    return provider != null ? provider() : DateTime.now();
  }

  /// Jalur tunggal rekonsiliasi pengingat kalender tanam.
  ///
  /// - Menggunakan ID `100000 + id * 10 + 0/1/2`.
  /// - Membatalkan pengingat kalender lama/usang termasuk ID legacy `id * 10 + 0/1/2`.
  /// - Menghormati pengaturan notifikasi user.
  /// - Tidak pernah menyentuh notifikasi fitur lain (90000-90005, 9999, dll).
  Future<void> reconcileCalendarReminders(
    List<Map<String, dynamic>> activeSchedules, {
    Iterable<int> knownScheduleIds = const [],
  }) async {
    final idsToCancel = <int>{};

    // 1. Batalkan semua pending notification di rentang kalender (100000+)
    final pendingNotifications = await _fetchPendingNotifications();
    final pendingById = <int, PendingNotificationInfo>{};
    for (final item in pendingNotifications) {
      pendingById[item.id] = item;
      if (item.id >= calendarNotificationIdBase &&
          !_protectedSystemIds.contains(item.id)) {
        idsToCancel.add(item.id);
      }
    }

    // 2. Kumpulkan ID jadwal yang dikenal + aktif untuk membersihkan ID baru & legacy
    final allScheduleIds = <int>{...knownScheduleIds};
    for (final schedule in activeSchedules) {
      final rawId = schedule['id'];
      if (rawId is int) {
        allScheduleIds.add(rawId);
      }
    }

    for (final scheduleId in allScheduleIds) {
      for (int slot = 0; slot < 3; slot++) {
        idsToCancel.add(calendarNotificationId(scheduleId, slot));
        final legacyId = legacyCalendarNotificationId(scheduleId, slot);
        final pendingLegacy = pendingById[legacyId];
        if (pendingLegacy != null &&
            legacyId >= 0 &&
            legacyId < _morningBriefingId &&
            !_protectedSystemIds.contains(legacyId) &&
            isCalendarReminderNotification(pendingLegacy)) {
          idsToCancel.add(legacyId);
        }
      }
    }

    for (final id in idsToCancel) {
      try {
        await _cancelCalendarNotification(id);
      } catch (e) {
        AppLogger().warning(
          'NotificationScheduler',
          'Gagal membatalkan notifikasi kalender id=$id',
          e,
        );
      }
    }

    // 3. Jadwalkan ulang seluruh pengingat aktif yang masih di masa depan
    final settings = getSettings();
    final now = _now();

    for (final schedule in activeSchedules) {
      final scheduleId = schedule['id'];
      if (scheduleId is! int) continue;

      final plantName =
          schedule['nama_tanaman']?.toString().trim().isNotEmpty == true
              ? schedule['nama_tanaman'].toString().trim()
              : 'Kegiatan Pertanian';
      final rawDate = schedule['tanggal_tanam']?.toString();
      if (rawDate == null || rawDate.isEmpty) continue;

      final parsed = DateTime.tryParse(rawDate);
      if (parsed == null) continue;
      final localDateTime = parsed.toLocal();

      await _scheduleRemindersForEntry(
        scheduleId: scheduleId,
        plantName: plantName,
        scheduledDateTime: localDateTime,
        settings: settings,
        now: now,
      );
    }
  }

  Future<void> _scheduleRemindersForEntry({
    required int scheduleId,
    required String plantName,
    required DateTime scheduledDateTime,
    required NotificationSettings settings,
    required DateTime now,
  }) async {
    final timeFormatted =
        '${scheduledDateTime.hour.toString().padLeft(2, '0')}:'
        '${scheduledDateTime.minute.toString().padLeft(2, '0')}';

    // Slot 0: 1 day before
    if (settings.reminder1DayBefore) {
      final reminderTime = scheduledDateTime.subtract(const Duration(days: 1));
      if (reminderTime.isAfter(now)) {
        await _scheduleCalendarNotification(
          id: calendarNotificationId(scheduleId, 0),
          title: '📅 Pengingat Besok',
          body: 'Besok jam $timeFormatted ada kegiatan: $plantName',
          scheduledDate: reminderTime,
        );
      }
    }

    // Slot 1: 1 hour before
    if (settings.reminder1HourBefore) {
      final reminderTime = scheduledDateTime.subtract(const Duration(hours: 1));
      if (reminderTime.isAfter(now)) {
        await _scheduleCalendarNotification(
          id: calendarNotificationId(scheduleId, 1),
          title: '⏰ 1 Jam Lagi!',
          body: '1 jam lagi jam $timeFormatted ada kegiatan: $plantName',
          scheduledDate: reminderTime,
        );
      }
    }

    // Slot 2: At scheduled time
    if (settings.reminderAtTime) {
      if (scheduledDateTime.isAfter(now)) {
        await _scheduleCalendarNotification(
          id: calendarNotificationId(scheduleId, 2),
          title: '🌱 Waktunya: $plantName',
          body: 'Sekarang saatnya kegiatan $plantName.',
          scheduledDate: scheduledDateTime,
        );
      }
    }
  }

  /// Schedule calendar-based reminders for a planting schedule
  Future<void> scheduleCalendarReminders({
    required int scheduleId,
    required String plantName,
    required DateTime scheduledDateTime,
  }) async {
    await cancelCalendarReminders(scheduleId);
    await _scheduleRemindersForEntry(
      scheduleId: scheduleId,
      plantName: plantName,
      scheduledDateTime: scheduledDateTime.toLocal(),
      settings: getSettings(),
      now: _now(),
    );
  }

  /// Cancel all calendar reminders for a schedule (current + verified legacy IDs)
  Future<void> cancelCalendarReminders(int scheduleId) async {
    final pendingNotifications = await _fetchPendingNotifications();
    final pendingById = <int, PendingNotificationInfo>{
      for (final item in pendingNotifications) item.id: item,
    };

    for (int slot = 0; slot < 3; slot++) {
      await _cancelCalendarNotification(calendarNotificationId(scheduleId, slot));
      final legacyId = legacyCalendarNotificationId(scheduleId, slot);
      final pendingLegacy = pendingById[legacyId];
      if (pendingLegacy != null &&
          legacyId >= 0 &&
          legacyId < _morningBriefingId &&
          !_protectedSystemIds.contains(legacyId) &&
          isCalendarReminderNotification(pendingLegacy)) {
        await _cancelCalendarNotification(legacyId);
      }
    }
  }
}
