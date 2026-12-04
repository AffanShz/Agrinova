import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:agrinova/core/constants/env_config.dart';
import 'package:agrinova/core/services/app_logger.dart';
import 'package:agrinova/core/services/pinned_http_client.dart';

/// Device integrity & anti-tampering report (OWASP MASVS-RESILIENCE-1/2/4,
/// MASWE-0097/0102, MASTG-TEST-0045/0046/0047/0049).
class DeviceSecurityReport {
  final bool isRootedOrJailbroken;
  final bool isDebuggerAttached;
  final bool isHookingDetected;
  final bool isEmulator;
  final bool isDebuggableBuild;
  final String signingCertSha256;
  final bool isSignatureValid;
  final List<String> threats;

  const DeviceSecurityReport({
    required this.isRootedOrJailbroken,
    required this.isDebuggerAttached,
    required this.isHookingDetected,
    required this.isEmulator,
    required this.isDebuggableBuild,
    required this.signingCertSha256,
    required this.isSignatureValid,
    required this.threats,
  });

  const DeviceSecurityReport.safe()
      : isRootedOrJailbroken = false,
        isDebuggerAttached = false,
        isHookingDetected = false,
        isEmulator = false,
        isDebuggableBuild = false,
        signingCertSha256 = '',
        isSignatureValid = true,
        threats = const [];

  bool get isCompromised =>
      isRootedOrJailbroken ||
      isDebuggerAttached ||
      isHookingDetected ||
      !isSignatureValid ||
      (kReleaseMode && isDebuggableBuild);
}

typedef IntegrityLoader = Future<Map<dynamic, dynamic>?> Function();

/// Bridges native Android/iOS integrity checks over `com.agrinova.app/security`.
class DeviceSecurityService {
  static final DeviceSecurityService _instance =
      DeviceSecurityService._internal();
  factory DeviceSecurityService() => _instance;
  DeviceSecurityService._internal()
      : _integrityLoader = _defaultLoader,
        _expectedSigningCertSha256 = null;

  @visibleForTesting
  DeviceSecurityService.forTesting({
    IntegrityLoader? integrityLoader,
    String? expectedSigningCertSha256,
  })  : _integrityLoader = integrityLoader ?? _defaultLoader,
        _expectedSigningCertSha256 = expectedSigningCertSha256;

  static const MethodChannel _channel =
      MethodChannel('com.agrinova.app/security');

  final IntegrityLoader _integrityLoader;
  final String? _expectedSigningCertSha256;

  static Future<Map<dynamic, dynamic>?> _defaultLoader() {
    return _channel.invokeMethod<Map<dynamic, dynamic>>('checkDeviceIntegrity');
  }

  Future<DeviceSecurityReport> checkIntegrity() async {
    try {
      final raw = await _integrityLoader();
      if (raw == null) {
        return const DeviceSecurityReport.safe();
      }

      final isRooted = raw['isRooted'] == true;
      final isDebugger = raw['isDebuggerAttached'] == true;
      final isHooking = raw['isHookingDetected'] == true;
      final isEmulator = raw['isEmulator'] == true;
      final isDebuggableBuild = raw['isDebuggableBuild'] == true;
      final actualSig = (raw['signingCertSha256'] ?? '')
          .toString()
          .replaceAll(':', '')
          .trim()
          .toLowerCase();

      final threats = <String>[
        if (raw['threats'] is List)
          ...(raw['threats'] as List).map((e) => e.toString()),
      ];

      final expectedSig = (_expectedSigningCertSha256 ??
              EnvConfig.androidSigningCertSha256)
          .replaceAll(':', '')
          .trim()
          .toLowerCase();

      var signatureValid = true;
      if (expectedSig.isNotEmpty) {
        signatureValid = actualSig.isNotEmpty &&
            PinnedHttpClient.constantTimeEquals(actualSig, expectedSig);
        if (!signatureValid && !threats.contains('signature_mismatch')) {
          threats.add('signature_mismatch');
        }
      }

      return DeviceSecurityReport(
        isRootedOrJailbroken: isRooted,
        isDebuggerAttached: isDebugger,
        isHookingDetected: isHooking,
        isEmulator: isEmulator,
        isDebuggableBuild: isDebuggableBuild,
        signingCertSha256: actualSig,
        isSignatureValid: signatureValid,
        threats: List.unmodifiable(threats),
      );
    } on MissingPluginException {
      // Desktop / test environments without native channel handler
      return const DeviceSecurityReport.safe();
    } catch (e) {
      AppLogger().warning('DeviceSecurityService', 'Integrity check error', e);
      return const DeviceSecurityReport.safe();
    }
  }
}
