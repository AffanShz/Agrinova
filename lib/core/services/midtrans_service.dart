import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/utils/security_validators.dart';

enum PaymentStatus {
  success,
  pending,
  failed,
  unknown,
}

class MidtransTransactionResult {
  final String orderId;
  final String? token;
  final String redirectUrl;
  final bool isLiveSandbox;
  final String? errorMessage;

  MidtransTransactionResult({
    required this.orderId,
    this.token,
    required this.redirectUrl,
    required this.isLiveSandbox,
    this.errorMessage,
  });
}

class MidtransService {
  static final MidtransService _instance = MidtransService._internal();
  factory MidtransService() => _instance;
  MidtransService._internal();

  static const Duration _createTransactionTimeout = Duration(seconds: 20);
  static const Set<String> _allowedPaymentHosts = {
    'app.midtrans.com',
    'app.sandbox.midtrans.com',
  };
  static const Set<String> _allowedSimulatorHosts = {
    'simulator.sandbox.midtrans.com',
  };

  SupabaseClient get _supabase => Supabase.instance.client;

  Future<MidtransTransactionResult> createTransaction({
    required String planName,
    required int amount,
    String paymentMethod = 'qris',
    String? productId,
  }) async {
    try {
      final session = _supabase.auth.currentSession;
      if (session == null) {
        throw Exception('Sesi tidak ditemukan. Silakan masuk kembali.');
      }

      // IMPORTANT: Do NOT automatically retry createTransaction on timeout
      // to avoid duplicate payment charges/orders.
      final response = await _supabase.functions.invoke(
        'create-midtrans-payment',
        body: {
          'planName': planName,
          'amount': amount,
          'paymentMethod': paymentMethod,
          if (productId != null) 'productId': productId,
        },
      ).timeout(_createTransactionTimeout);

      if (response.status == 200 && response.data != null) {
        final data = response.data is Map<String, dynamic>
            ? response.data as Map<String, dynamic>
            : Map<String, dynamic>.from(response.data as Map);

        final orderId = data['order_id'] as String;
        final token = data['token'] as String?;
        final redirectUrl = data['redirect_url'] as String? ?? '';

        if (redirectUrl.isEmpty) {
          throw Exception('URL pembayaran tidak diterima dari server.');
        }

        return MidtransTransactionResult(
          orderId: orderId,
          token: token,
          redirectUrl: redirectUrl,
          isLiveSandbox: true,
        );
      }

      // Ekstrak pesan error dari Edge Function jika ada
      String serverError = 'Gagal membuat tagihan (Status ${response.status}).';
      try {
        final errData = response.data is Map
            ? Map<String, dynamic>.from(response.data as Map)
            : null;
        if (errData != null && errData['error'] != null) {
          serverError = errData['error'].toString();
        }
      } catch (_) {}

      throw Exception(serverError);
    } on TimeoutException catch (e) {
      AppLogger().warning(
        'MidtransService',
        'Timeout saat membuat transaksi pembayaran',
        e,
      );
      throw TimeoutException(
        'Permintaan pembuatan tagihan melebihi batas waktu. Periksa status pembayaran Anda sebelum mencoba lagi.',
      );
    } catch (e) {
      AppLogger().warning('MidtransService', 'Error memanggil Edge Function', e);
      rethrow;
    }
  }

  /// Membuka link pembayaran Snap di Web Browser eksternal
  Future<bool> openPaymentUrl(String url) async {
    try {
      if (!SecurityValidators.isSafeExternalUrl(
        url,
        allowedHosts: _allowedPaymentHosts,
      )) {
        AppLogger().warning('MidtransService', 'Blocked unsafe payment URL');
        return false;
      }
      final uri = Uri.parse(url.trim());
      if (await canLaunchUrl(uri)) {
        return await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      AppLogger().warning('MidtransService', 'Gagal membuka URL pembayaran', e);
    }
    return false;
  }

  /// Membuka Simulator Resmi Midtrans di Browser (hanya untuk mode demo)
  Future<bool> openMidtransSimulator({String type = 'qris'}) async {
    try {
      final url = _simulatorUrlFor(type);
      if (!SecurityValidators.isSafeExternalUrl(
        url,
        allowedHosts: _allowedSimulatorHosts,
      )) {
        AppLogger().warning('MidtransService', 'Blocked unsafe simulator URL');
        return false;
      }
      final uri = Uri.parse(url);
      if (await canLaunchUrl(uri)) {
        return await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      AppLogger().warning('MidtransService', 'Gagal membuka simulator Midtrans', e);
    }
    return false;
  }

  String _simulatorUrlFor(String type) {
    switch (type) {
      case 'va_bca':
        return 'https://simulator.sandbox.midtrans.com/bca/va/index';
      case 'va_bni':
        return 'https://simulator.sandbox.midtrans.com/bni/va/index';
      case 'va_bri':
        return 'https://simulator.sandbox.midtrans.com/bri/va/index';
      case 'va_mandiri':
        return 'https://simulator.sandbox.midtrans.com/openapi/va/index?bank=mandiri';
      case 'va_permata':
        return 'https://simulator.sandbox.midtrans.com/permata/va/index';
      case 'va':
        return 'https://simulator.sandbox.midtrans.com/bni/va/index';
      case 'qris':
      default:
        return 'https://simulator.sandbox.midtrans.com/qris/index';
    }
  }
}
