import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Shared hardened [FlutterSecureStorage] configuration compliant with
/// OWASP MASVS-STORAGE-1 (MASWE-0006, MASWE-0007, MASTG-TEST-0200, MASTG-TEST-0052).
///
/// Uses `resetOnError: false` to avoid wiping encryption keys or user sessions
/// on transient Android Keystore failures, and `migrateOnAlgorithmChange: true`
/// so existing keys remain readable across cipher upgrades.
///
/// iOS options intentionally remain at default [IOSOptions] to match `develop`
/// and preserve readability of existing Keychain items (iOS migration will be
/// handled separately).
FlutterSecureStorage createHardenedSecureStorage() {
  return const FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      migrateOnAlgorithmChange: true,
      keyCipherAlgorithm:
          KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
      storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding,
    ),
  );
}
