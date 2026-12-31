import 'package:flutter/material.dart';
import 'package:agrinova/core/services/cache_service.dart';

/// Self-contained recovery root widget displayed when local encrypted storage
/// (Android Keystore / iOS Keychain / Hive) fails to initialize at startup.
///
/// Intentionally does NOT depend on Hive boxes, EasyLocalization, BLoCs, or
/// repositories so it always renders cleanly without getting stuck on splash.
class StorageRecoveryApp extends StatefulWidget {
  const StorageRecoveryApp({
    super.key,
    required this.initialError,
    required this.onRetry,
    required this.appBuilder,
    this.onResetLocalData,
  });

  final Object initialError;
  final Future<void> Function() onRetry;
  final Future<void> Function()? onResetLocalData;
  final Widget Function() appBuilder;

  @override
  State<StorageRecoveryApp> createState() => _StorageRecoveryAppState();
}

class _StorageRecoveryAppState extends State<StorageRecoveryApp> {
  late Object _currentError;
  bool _isLoading = false;
  bool _recovered = false;

  @override
  void initState() {
    super.initState();
    _currentError = widget.initialError;
  }

  bool get _isMissingKeyWithExistingData =>
      _currentError is CacheEncryptionKeyMissingException;

  Future<void> _handleRetry() async {
    if (_isLoading) return;
    setState(() {
      _isLoading = true;
    });

    try {
      await widget.onRetry();
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _recovered = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _currentError = e;
      });
    }
  }

  Future<void> _confirmAndResetLocalData(BuildContext dialogContext) async {
    final resetCallback = widget.onResetLocalData;
    if (resetCallback == null || _isLoading) return;

    final confirmed = await showDialog<bool>(
      context: dialogContext,
      barrierDismissible: false,
      builder: (context) {
        return AlertDialog(
          title: const Text('Reset Data Lokal?'),
          content: const Text(
            'Semua data lokal di perangkat ini (termasuk jadwal tanam dan riwayat chat lokal) akan dihapus dan penyimpanan akan dibuat ulang. Tindakan ini tidak dapat dibatalkan.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Ya, Reset Data'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isLoading = true;
    });

    try {
      await resetCallback();
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _recovered = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _currentError = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_recovered) {
      return widget.appBuilder();
    }

    final title = _isMissingKeyWithExistingData
        ? 'Kunci Penyimpanan Tidak Ditemukan'
        : 'Gagal Membuka Penyimpanan Aman';
    final description = _isMissingKeyWithExistingData
        ? 'Data lokal masih tersimpan di perangkat, tetapi kunci enkripsinya tidak ditemukan. Data Anda tidak dihapus secara otomatis. Silakan coba lagi atau pilih Reset Data Lokal jika ingin memulai ulang penyimpanan.'
        : 'Penyimpanan aman perangkat sedang tidak dapat diakses. Data lokal Anda tetap aman dan tidak dihapus. Silakan coba lagi.';

    return MaterialApp(
      title: 'AgriNova',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.green),
        scaffoldBackgroundColor: const Color(0xFFF8F9FA),
        useMaterial3: true,
      ),
      home: Builder(
        builder: (screenContext) {
          return Scaffold(
            body: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _isMissingKeyWithExistingData
                              ? Icons.key_off_rounded
                              : Icons.lock_clock_rounded,
                          size: 64,
                          color: Colors.green.shade700,
                        ),
                        const SizedBox(height: 20),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1F2937),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          description,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 14,
                            height: 1.5,
                            color: Color(0xFF4B5563),
                          ),
                        ),
                        const SizedBox(height: 28),
                        if (_isLoading)
                          const CircularProgressIndicator()
                        else ...[
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: _handleRetry,
                              child: const Text('Coba Lagi'),
                            ),
                          ),
                          if (_isMissingKeyWithExistingData &&
                              widget.onResetLocalData != null) ...[
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.red.shade700,
                                  side: BorderSide(color: Colors.red.shade300),
                                ),
                                onPressed: () =>
                                    _confirmAndResetLocalData(screenContext),
                                child: const Text('Reset Data Lokal'),
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
