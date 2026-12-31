import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:agrinova/core/constants/colors.dart';
import 'package:agrinova/features/calendar/bloc/calendar_bloc.dart';
import 'package:agrinova/widgets/scale_on_press.dart';
import 'package:agrinova/widgets/app_toast.dart';
import 'package:agrinova/core/services/notification_service.dart';
import 'package:agrinova/core/services/notification_scheduler.dart';
import 'package:agrinova/core/services/app_logger.dart';

/// Bottom Sheet modern dan ergonomis untuk Menambah atau Mengubah Jadwal Tanam
/// Mengikuti prinsip antislop: tipografi terstruktur, target sentuh optimal,
/// preset waktu bertani realistis, dan integrasi penuh dengan CalendarBloc.
class AddScheduleSheet extends StatefulWidget {
  final CalendarBloc calendarBloc;
  final bool isEdit;
  final Map<String, dynamic>? event;
  final DateTime initialDate;

  const AddScheduleSheet({
    super.key,
    required this.calendarBloc,
    required this.isEdit,
    this.event,
    required this.initialDate,
  });

  static Future<void> show(
    BuildContext context, {
    required CalendarBloc calendarBloc,
    required bool isEdit,
    Map<String, dynamic>? event,
    required DateTime initialDate,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => AddScheduleSheet(
        calendarBloc: calendarBloc,
        isEdit: isEdit,
        event: event,
        initialDate: initialDate,
      ),
    );
  }

  @override
  State<AddScheduleSheet> createState() => _AddScheduleSheetState();
}

class _AddScheduleSheetState extends State<AddScheduleSheet> {
  late final TextEditingController _nameController;
  late final TextEditingController _noteController;

  late DateTime _selectedDate;
  late TimeOfDay _selectedTime;
  String? _selectedCategory;
  String? _nameError;
  bool _isSaving = false;

  // Preset kategori kegiatan pertanian umum di Indonesia
  static const List<Map<String, dynamic>> _quickActivities = [
    {
      'label': 'Penyiraman',
      'icon': Icons.water_drop_outlined,
      'prefix': 'Penyiraman Tanaman',
    },
    {
      'label': 'Pemupukan',
      'icon': Icons.grain_outlined,
      'prefix': 'Pemupukan NPK / Organik',
    },
    {
      'label': 'Semprot Hama',
      'icon': Icons.pest_control_outlined,
      'prefix': 'Penyemprotan Hama',
    },
    {
      'label': 'Tanam Bibit',
      'icon': Icons.eco_outlined,
      'prefix': 'Tanam Bibit',
    },
    {
      'label': 'Penyiangan',
      'icon': Icons.content_cut_outlined,
      'prefix': 'Penyiangan Gulma',
    },
    {
      'label': 'Panen',
      'icon': Icons.shopping_basket_outlined,
      'prefix': 'Panen Hasil Tani',
    },
  ];

  // Preset waktu bertani yang lazim di lapangan
  static const List<Map<String, dynamic>> _timePresets = [
    {
      'label': 'Pagi Sejuk',
      'time': TimeOfDay(hour: 6, minute: 30),
      'icon': Icons.wb_sunny_outlined,
    },
    {
      'label': 'Pagi 08:00',
      'time': TimeOfDay(hour: 8, minute: 0),
      'icon': Icons.wb_sunny_rounded,
    },
    {
      'label': 'Sore 16:00',
      'time': TimeOfDay(hour: 16, minute: 0),
      'icon': Icons.cloud_outlined,
    },
    {
      'label': 'Sore 17:15',
      'time': TimeOfDay(hour: 17, minute: 15),
      'icon': Icons.nights_stay_outlined,
    },
  ];

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate;
    _selectedTime = const TimeOfDay(hour: 7, minute: 0);

    String initialName = '';
    String initialNote = '';

    if (widget.isEdit && widget.event != null) {
      initialName = widget.event!['nama_tanaman'] ?? '';
      initialNote = widget.event!['catatan'] ?? '';

      final dateStr = widget.event!['tanggal_tanam'];
      if (dateStr is String) {
        try {
          final dt = DateTime.parse(dateStr);
          _selectedDate = DateTime(dt.year, dt.month, dt.day);
          _selectedTime = TimeOfDay(hour: dt.hour, minute: dt.minute);
        } catch (_) {}
      }

      // Deteksi kategori jika cocok dengan prefix
      for (final act in _quickActivities) {
        if (initialName.toLowerCase().contains(act['label'].toString().toLowerCase())) {
          _selectedCategory = act['label'] as String;
          break;
        }
      }
    }

    _nameController = TextEditingController(text: initialName);
    _noteController = TextEditingController(text: initialNote);

    _nameController.addListener(() {
      if (_nameError != null && _nameController.text.trim().isNotEmpty) {
        setState(() => _nameError = null);
      }
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _onCategorySelected(Map<String, dynamic> act) {
    final label = act['label'] as String;
    final prefix = act['prefix'] as String;

    setState(() {
      if (_selectedCategory == label) {
        _selectedCategory = null;
      } else {
        _selectedCategory = label;
        // Jika nama masih kosong atau sama dengan prefix sebelumnya, ganti dengan prefix baru
        if (_nameController.text.trim().isEmpty ||
            _quickActivities.any((a) => a['prefix'] == _nameController.text.trim())) {
          _nameController.text = prefix;
        }
      }
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate.isBefore(now.subtract(const Duration(days: 365)))
          ? now
          : _selectedDate,
      firstDate: now.subtract(const Duration(days: 365)),
      lastDate: DateTime(2035, 12, 31),
      locale: context.locale,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: AppColors.primaryGreen,
              onPrimary: Colors.white,
              onSurface: Color(0xFF1E293B),
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: AppColors.primaryGreen,
              onPrimary: Colors.white,
              onSurface: Color(0xFF1E293B),
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      setState(() => _selectedTime = picked);
    }
  }

  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  Future<void> _handleSave() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() {
        _nameError = 'Nama kegiatan tidak boleh kosong';
      });
      return;
    }

    setState(() => _isSaving = true);

    final finalDateTime = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedTime.hour,
      _selectedTime.minute,
    );
    final note = _noteController.text.trim();

    try {
      if (widget.isEdit && widget.event != null) {
        final scheduleId = widget.event!['id'] as int;

        widget.calendarBloc.add(
          UpdateSchedule(
            id: scheduleId,
            namaTanaman: name,
            tanggalTanam: finalDateTime,
            catatan: note.isNotEmpty ? note : null,
          ),
        );

        // Cancel notifikasi lama & buat yang baru jika di masa depan
        final scheduler = NotificationScheduler();
        await scheduler.cancelCalendarReminders(scheduleId);

        if (finalDateTime.isAfter(DateTime.now())) {
          await _scheduleNotifications(
            scheduleId,
            name,
            finalDateTime,
            _selectedTime,
          );
        }

        if (mounted) {
          AppToast.show(
            context,
            message: 'calendar.update_success'.tr(),
            type: ToastType.success,
            icon: Icons.check_circle_outline,
          );
        }
      } else {
        widget.calendarBloc.add(
          AddSchedule(
            namaTanaman: name,
            tanggalTanam: finalDateTime,
            catatan: note.isNotEmpty ? note : null,
          ),
        );

        if (mounted) {
          AppToast.show(
            context,
            message: 'calendar.add_success'.tr(),
            type: ToastType.success,
            icon: Icons.add_task_rounded,
          );
        }
      }

      if (mounted) {
        Navigator.pop(context);
      }
    } catch (e) {
      setState(() => _isSaving = false);
      if (mounted) {
        AppToast.show(
          context,
          message: 'Gagal menyimpan: $e',
          type: ToastType.error,
          icon: Icons.error_outline,
        );
      }
    }
  }

  Future<void> _scheduleNotifications(
    int scheduleId,
    String plantName,
    DateTime dateTime,
    TimeOfDay time,
  ) async {
    try {
      final notif = NotificationService();
      await notif.init();

      final timeFormatted =
          '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

      // 1. Notifikasi tepat waktu
      if (dateTime.isAfter(DateTime.now())) {
        await notif.scheduleNotification(
          id: 100000 + scheduleId * 10 + 0,
          title: '🌱 Waktunya: $plantName',
          body: 'Sekarang saatnya kegiatan $plantName.',
          scheduledDate: dateTime,
        );
      }

      // 2. Notifikasi H-1
      final oneDayBefore = dateTime.subtract(const Duration(days: 1));
      if (oneDayBefore.isAfter(DateTime.now())) {
        await notif.scheduleNotification(
          id: 100000 + scheduleId * 10 + 1,
          title: '📅 Pengingat Besok',
          body: 'Besok jam $timeFormatted ada kegiatan: $plantName',
          scheduledDate: oneDayBefore,
        );
      }

      // 3. Notifikasi 1 jam sebelum
      final oneHourBefore = dateTime.subtract(const Duration(hours: 1));
      if (oneHourBefore.isAfter(DateTime.now())) {
        await notif.scheduleNotification(
          id: 100000 + scheduleId * 10 + 2,
          title: '⏰ 1 Jam Lagi!',
          body: '1 jam lagi jam $timeFormatted ada kegiatan: $plantName',
          scheduledDate: oneHourBefore,
        );
      }
    } catch (e) {
      AppLogger().warning('AddScheduleSheet', 'Notification scheduling error', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final now = DateTime.now();
    final isToday = _isSameDay(_selectedDate, now);
    final isTomorrow = _isSameDay(_selectedDate, now.add(const Duration(days: 1)));

    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(28),
          topRight: Radius.circular(28),
        ),
      ),
      padding: EdgeInsets.only(
        bottom: bottomInset + 20,
        top: 12,
        left: 20,
        right: 20,
      ),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.90,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag Handle
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Header Row
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.primaryGreen.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      widget.isEdit
                          ? Icons.edit_calendar_rounded
                          : Icons.add_circle_outline_rounded,
                      color: AppColors.primaryGreen,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.isEdit
                              ? 'calendar.edit_schedule'.tr()
                              : 'calendar.add_schedule'.tr(),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Atur jadwal tanam & pengingat otomatis',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey[600],
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                    color: Colors.grey[500],
                    splashRadius: 20,
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // Section 1: Preset Kegiatan Cepat
              Text(
                'Pilih Jenis Kegiatan Cepat',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey[800],
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _quickActivities.map((act) {
                    final label = act['label'] as String;
                    final icon = act['icon'] as IconData;
                    final isSelected = _selectedCategory == label;

                    return Padding(
                      padding: const EdgeInsets.only(right: 8.0),
                      child: ScaleOnPress(
                        onTap: () => _onCategorySelected(act),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppColors.primaryGreen
                                : const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isSelected
                                  ? AppColors.primaryGreen
                                  : Colors.transparent,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                icon,
                                size: 16,
                                color: isSelected
                                    ? Colors.white
                                    : const Color(0xFF475569),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? Colors.white
                                      : const Color(0xFF334155),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 18),

              // Section 2: Nama Kegiatan / Tanaman Input
              _buildInputLabel(
                label: 'Nama Kegiatan / Tanaman',
                isRequired: true,
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _nameError != null
                        ? Colors.red
                        : const Color(0xFFE2E8F0),
                    width: _nameError != null ? 1.5 : 1.0,
                  ),
                ),
                child: TextField(
                  controller: _nameController,
                  textInputAction: TextInputAction.next,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFF1E293B),
                    fontWeight: FontWeight.w500,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Misal: Pemupukan Padi, Penyiraman Tomat',
                    hintStyle: TextStyle(
                      fontSize: 13,
                      color: Colors.grey[400],
                      fontWeight: FontWeight.normal,
                    ),
                    prefixIcon: const Icon(
                      Icons.spa_outlined,
                      color: AppColors.primaryGreen,
                      size: 20,
                    ),
                    suffixIcon: _nameController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            color: Colors.grey[400],
                            onPressed: () {
                              _nameController.clear();
                              setState(() {});
                            },
                          )
                        : null,
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                  ),
                ),
              ),
              if (_nameError != null) ...[
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(left: 6.0),
                  child: Text(
                    _nameError!,
                    style: const TextStyle(
                      color: Colors.red,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 18),

              // Section 3: Tanggal Kegiatan
              _buildInputLabel(
                label: 'Tanggal Kegiatan',
                isRequired: true,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ScaleOnPress(
                      onTap: _pickDate,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: AppColors.primaryGreen.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(
                                Icons.calendar_month_rounded,
                                color: AppColors.primaryGreen,
                                size: 18,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    DateFormat(
                                      'EEEE, d MMMM y',
                                      context.locale.languageCode,
                                    ).format(_selectedDate),
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF1E293B),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    isToday
                                        ? 'Hari ini'
                                        : (isTomorrow ? 'Besok' : 'Terjadwal'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isToday
                                          ? AppColors.primaryGreen
                                          : Colors.grey[500],
                                      fontWeight: isToday
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Icon(
                              Icons.arrow_drop_down_rounded,
                              color: Colors.grey,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Quick Date Shortcuts
              Row(
                children: [
                  _buildQuickDateChip(
                    label: 'Hari Ini',
                    isSelected: isToday,
                    onTap: () => setState(() => _selectedDate = now),
                  ),
                  const SizedBox(width: 8),
                  _buildQuickDateChip(
                    label: 'Besok',
                    isSelected: isTomorrow,
                    onTap: () => setState(() =>
                        _selectedDate = now.add(const Duration(days: 1))),
                  ),
                  const SizedBox(width: 8),
                  _buildQuickDateChip(
                    label: 'Lusa',
                    isSelected: _isSameDay(
                      _selectedDate,
                      now.add(const Duration(days: 2)),
                    ),
                    onTap: () => setState(() =>
                        _selectedDate = now.add(const Duration(days: 2))),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Section 4: Jam & Waktu Kegiatan
              _buildInputLabel(
                label: 'Jam Kegiatan (Alarm Berdering)',
                isRequired: true,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ScaleOnPress(
                      onTap: _pickTime,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: AppColors.primaryGreen.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(
                                Icons.access_time_filled_rounded,
                                color: AppColors.primaryGreen,
                                size: 18,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                '${_selectedTime.hour.toString().padLeft(2, '0')} : ${_selectedTime.minute.toString().padLeft(2, '0')} WIB',
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF1E293B),
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: const Color(0xFFCBD5E1),
                                ),
                              ),
                              child: const Text(
                                'Ubah',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF475569),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              // Quick Time Presets
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: _timePresets.map((preset) {
                    final time = preset['time'] as TimeOfDay;
                    final isSelected = _selectedTime.hour == time.hour &&
                        _selectedTime.minute == time.minute;

                    return Padding(
                      padding: const EdgeInsets.only(right: 8.0),
                      child: ScaleOnPress(
                        onTap: () => setState(() => _selectedTime = time),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppColors.primaryGreen.withValues(alpha: 0.12)
                                : const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isSelected
                                  ? AppColors.primaryGreen
                                  : Colors.transparent,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                preset['icon'] as IconData,
                                size: 13,
                                color: isSelected
                                    ? AppColors.primaryGreen
                                    : const Color(0xFF64748B),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                preset['label'] as String,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? AppColors.primaryGreen
                                      : const Color(0xFF334155),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 18),

              // Section 5: Catatan Tambahan (Opsional)
              _buildInputLabel(
                label: 'Catatan Tambahan (Opsional)',
                isRequired: false,
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: TextField(
                  controller: _noteController,
                  maxLines: 2,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF1E293B),
                  ),
                  decoration: InputDecoration(
                    hintText: 'Misal: Dosis pupuk 200gr/liter, petak barat',
                    hintStyle: TextStyle(
                      fontSize: 12,
                      color: Colors.grey[400],
                    ),
                    prefixIcon: const Padding(
                      padding: EdgeInsets.only(bottom: 24.0),
                      child: Icon(
                        Icons.notes_rounded,
                        color: AppColors.primaryGreen,
                        size: 20,
                      ),
                    ),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),

              // Info Badge: Pengingat Otomatis
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primaryGreen.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.primaryGreen.withValues(alpha: 0.20),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.notifications_active_rounded,
                      color: AppColors.primaryGreen,
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Alarm pengingat otomatis dikirim H-1 (pukul 18:00), 1 jam sebelum, dan tepat waktu saat jadwal tiba.',
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.4,
                          color: Colors.grey[800],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),

              // Action Buttons (Batal & Simpan)
              Row(
                children: [
                  Expanded(
                    flex: 1,
                    child: ScaleOnPress(
                      onTap: _isSaving ? null : () => Navigator.pop(context),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          'common.cancel'.tr(),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF64748B),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: ScaleOnPress(
                      onTap: _isSaving ? null : _handleSave,
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          color: AppColors.primaryGreen,
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primaryGreen.withValues(alpha: 0.25),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: _isSaving
                            ? const SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(
                                    Icons.check_circle_outline_rounded,
                                    color: Colors.white,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    widget.isEdit
                                        ? 'Perbarui Jadwal'
                                        : 'calendar.save_schedule'.tr(),
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInputLabel({required String label, required bool isRequired}) {
    return Row(
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Color(0xFF334155),
          ),
        ),
        if (isRequired)
          const Text(
            ' *',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.bold,
              color: Colors.red,
            ),
          ),
      ],
    );
  }

  Widget _buildQuickDateChip({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return ScaleOnPress(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primaryGreen.withValues(alpha: 0.12)
              : const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppColors.primaryGreen : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            color: isSelected ? AppColors.primaryGreen : const Color(0xFF334155),
          ),
        ),
      ),
    );
  }
}
