import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Shared hardened [FlutterSecureStorage] configuration compliant with
/// OWASP MASVS-STORAGE-1 (MASWE-0006, MASWE-0007, MASTG-TEST-0200, MASTG-TEST-0052).
FlutterSecureStorage createHardenedSecureStorage() {
  return const FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: true,
      migrateOnAlgorithmChange: true,
      keyCipherAlgorithm:
          KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
      storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding,
    ),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
  );
}
