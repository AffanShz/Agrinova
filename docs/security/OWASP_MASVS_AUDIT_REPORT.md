# OWASP MASVS v2.1, MASWE & MASTG Security Audit & Remediation Report

**Project:** `agrinova` (`petani_maju`)  
**Audit Date:** 2026-12-05  
**Standards:** OWASP MASVS v2.1, OWASP MASWE, OWASP MASTG  
**Target Branch:** `audit` (PR from `fix/owasp-masvs-maswe-mastg`)

---

## 1. Executive Summary

A full-stack static and automated security audit was performed across Flutter/Dart source code (`lib/`), Android/iOS native configurations (`android/`, `ios/`), build/obfuscation settings, CI pipelines, and Supabase Edge Functions/migrations.

All identified **Critical**, **High**, **Medium**, and **Low** findings have been remediated and verified with an automated OWASP compliance test suite (`test/security/owasp_masvs_compliance_test.dart`), `flutter analyze`, `flutter test`, and `flutter build apk --debug`.

| OWASP MASVS Domain | Key Controls Verified | Status |
| :--- | :--- | :--- |
| **MASVS-STORAGE** | Hive AES-256 + Keystore/Keychain (`RSA_ECB_OAEPwithSHA_256` + `AES_GCM`), `FLAG_SECURE`, iOS blur overlay, `dataExtractionRules`, `NotificationVisibility.private`, `AppLogger` PII/secret sanitization, keyboard cache disabled on password fields | **PASS** |
| **MASVS-CRYPTO** | `Hive.generateSecureKey()` (`Random.secure()`), 32-byte key validation & corruption recovery, constant-time comparisons, zero weak PRNG (`dart:math Random()`) | **PASS** |
| **MASVS-AUTH** | Guaranteed local sign-out & full cache/premium wipe on logout/revoked session, strong password policy (`>= 8` chars + letter + digit), server-side Midtrans plan catalog & quota RPC enforcement | **PASS** |
| **MASVS-NETWORK** | `usesCleartextTraffic="false"`, `network_security_config.xml` (system-only trust anchors), iOS `NSAllowsArbitraryLoads=false`, runtime HTTPS validation in `main.dart`, `PinnedHttpClient` with SHA-256 cert pinning & timeouts | **PASS** |
| **MASVS-PLATFORM** | Removed `SCHEDULE_EXACT_ALARM` & `FOREGROUND_SERVICE`, `READ_EXTERNAL_STORAGE` `maxSdkVersion="32"`, `filterTouchesWhenObscured`, `setHideOverlayWindows(true)`, allowlisted `https://` `url_launcher` | **PASS** |
| **MASVS-CODE** | R8 `isMinifyEnabled`/`isShrinkResources` + `android.util.Log` stripping, unused `google_generative_ai` removed, image magic-byte & size validation, PostgREST `ilike` escaping, `system_instruction` + bilingual prompt-injection guard, generic UI error messages, stricter lints & CI secret hygiene gate | **PASS** |
| **MASVS-RESILIENCE** | Native `com.agrinova.app/security` `MethodChannel` + `DeviceSecurityService` (root/jailbreak, debugger, Frida/Xposed hooking, emulator, debuggable build, APK signing cert SHA-256 verification), release payment checkout blocking | **PASS** |
| **MASVS-PRIVACY** | 24h location cache TTL, 3-decimal coordinate rounding (`~111m`), `LocationAccuracy.low` background weather checks, zero PII in logs | **PASS** |

---

## 2. Findings & Remediation Matrix

| ID | Severity | Finding | Location | OWASP MASVS | MASWE | MASTG Test | Status |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **F-01** | **Critical** | Client-controlled payment `amount` & missing webhook amount/idempotency check | `supabase/functions/create-midtrans-payment/index.ts`, `supabase/functions/midtrans-webhook/index.ts` | MASVS-AUTH-2 | MASWE-0039 | MASTG-TEST-0016 | **Fixed** |
| **F-02** | **High** | Client-supplied `p_daily_limit` in quota RPCs | `docs/security/supabase_owasp_hardening.sql` | MASVS-AUTH-2 | MASWE-0039 | MASTG-TEST-0016 | **Fixed** |
| **F-03** | **High** | Hardcoded Midtrans sandbox fallback links & dead demo payment sheet | `lib/features/premium/screens/purchase_premium_screen.dart` | MASVS-AUTH-2, MASVS-CODE-4 | MASWE-0039, MASWE-0083 | MASTG-TEST-0016, MASTG-TEST-0038 | **Fixed** |
| **F-04** | **High** | Incomplete session/cache cleanup on logout & revoked session | `lib/core/services/cache_service.dart`, `auth_bloc.dart`, `settings_screen.dart`, `app_bloc.dart` | MASVS-AUTH-1 | MASWE-0037 | MASTG-TEST-0017 | **Fixed** |
| **F-05** | **High** | HTTPS URL validation only in `assert()` (stripped in release) | `lib/main.dart`, `lib/core/constants/env_config.dart` | MASVS-NETWORK-1 | MASWE-0047 | MASTG-TEST-0020 | **Fixed** |
| **F-06** | **High** | `FlutterSecureStorage` missing explicit `AndroidOptions` / `IOSOptions` | `lib/core/services/secure_storage_config.dart`, `secure_local_storage.dart`, `cache_service.dart` | MASVS-STORAGE-1 | MASWE-0006, MASWE-0007 | MASTG-TEST-0200, MASTG-TEST-0052 | **Fixed** |
| **F-07** | **High** | `MIDTRANS_SERVER_KEY` placeholder in `.env.example` & production API proxy guidance | `.env.example` | MASVS-CRYPTO-2, MASVS-CODE-1 | MASWE-0014 | MASTG-TEST-0001, MASTG-TEST-0212 | **Fixed** (Note: proxy Gemini/OpenWeather via Edge Functions for production) |
| **F-08** | **Medium** | Missing `dataExtractionRules.xml` for Android 12+ D2D transfers | `android/app/src/main/res/xml/data_extraction_rules.xml`, `AndroidManifest.xml` | MASVS-STORAGE-2 | MASWE-0006 | MASTG-TEST-0009 | **Fixed** |
| **F-09** | **Medium** | Missing `network_security_config.xml` & certificate pinning client | `android/app/src/main/res/xml/network_security_config.xml`, `lib/core/services/pinned_http_client.dart` | MASVS-NETWORK-1/2 | MASWE-0050, MASWE-0052 | MASTG-TEST-0021, MASTG-TEST-0022 | **Fixed** |
| **F-10** | **Medium** | Missing `FLAG_SECURE` & iOS background app-switcher blur | `MainActivity.kt`, `AppDelegate.swift` | MASVS-STORAGE-2, MASVS-RESILIENCE-1 | MASWE-0005 | MASTG-TEST-0013, MASTG-TEST-0055 | **Fixed** |
| **F-11** | **Medium** | Missing tapjacking / overlay window protection | `MainActivity.kt` | MASVS-PLATFORM-1 | MASWE-0069 | MASTG-TEST-0030 | **Fixed** |
| **F-12** | **Medium** | Missing native root/jailbreak, debugger, Frida & signature integrity checks | `MainActivity.kt`, `AppDelegate.swift`, `lib/core/services/device_security_service.dart` | MASVS-RESILIENCE-1/2 | MASWE-0097, MASWE-0102 | MASTG-TEST-0045, MASTG-TEST-0047, MASTG-TEST-0049 | **Fixed** |
| **F-13** | **Medium** | `url_launcher` invoked without `https://` allowlist | `drug_detail_screen.dart`, `tips_detail_screen.dart`, `midtrans_service.dart`, `security_validators.dart` | MASVS-PLATFORM-1, MASVS-CODE-4 | MASWE-0066, MASWE-0083 | MASTG-TEST-0028, MASTG-TEST-0036 | **Fixed** |
| **F-14** | **Medium** | Unguarded `debugPrint` & unsanitized `error`/`stackTrace` in `AppLogger` | `lib/core/services/app_logger.dart` & 26 files across `lib/` | MASVS-STORAGE-2, MASVS-PRIVACY-1 | MASWE-0001 | MASTG-TEST-0003, MASTG-TEST-0205 | **Fixed** |
| **F-15** | **Medium** | Password fields missing `enableSuggestions: false` / `autocorrect: false` | `login_screen.dart`, `register_screen.dart` | MASVS-STORAGE-2 | MASWE-0005 | MASTG-TEST-0007 | **Fixed** |
| **F-16** | **Medium** | Hive encryption key lacks validation & corruption recovery | `lib/core/services/cache_service.dart` | MASVS-CRYPTO-2 | MASWE-0013 | MASTG-TEST-0212 | **Fixed** |
| **F-17** | **Medium** | Missing timeouts & unclosed HTTP client in streaming/API calls | `chatbot_service.dart`, `pest_services.dart`, `midtrans_service.dart`, `auth_repository.dart` | MASVS-CODE-4 | MASWE-0088 | MASTG-TEST-0035 | **Fixed** |
| **F-18** | **Medium** | Unvalidated image size/magic bytes & system prompt in `user` role | `pest_scanner_service.dart`, `chatbot_service.dart`, `pest_services.dart`, `chatbot_repository.dart` | MASVS-CODE-4 | MASWE-0085, MASWE-0086 | MASTG-TEST-0035 | **Fixed** |
| **F-19** | **Medium** | Notifications missing `NotificationVisibility.private` | `lib/core/services/notification_service.dart` | MASVS-STORAGE-2 | MASWE-0003 | MASTG-TEST-0209 | **Fixed** |
| **F-20** | **Medium** | High-accuracy background GPS & unrounded coordinates | `background_service.dart`, `location_service.dart`, `weather_service.dart` | MASVS-PRIVACY-1 | MASWE-0111 | MASTG-TEST-0036 | **Fixed** |
| **F-21** | **Low** | Over-privileged `SCHEDULE_EXACT_ALARM` & `FOREGROUND_SERVICE` | `AndroidManifest.xml`, `notification_service.dart` | MASVS-PLATFORM-1 | MASWE-0063 | MASTG-TEST-0025 | **Fixed** |
| **F-22** | **Low** | Broad R8 `-keep` rules & missing `android.util.Log` stripping | `android/app/proguard-rules.pro` | MASVS-CODE-4, MASVS-RESILIENCE-3 | MASWE-0083 | MASTG-TEST-0003, MASTG-TEST-0046 | **Fixed** |
| **F-23** | **Low** | Weak 6-char password policy, raw `$e` in UI, unescaped `ilike`, temp avatar path | `register_screen.dart`, `profile_screen.dart`, `calendar_bloc.dart`, `scanner_bloc.dart`, `pest_services.dart` | MASVS-AUTH-1, MASVS-CODE-4, MASVS-STORAGE-1 | MASWE-0035, MASWE-0085, MASWE-0006 | MASTG-TEST-0008, MASTG-TEST-0035, MASTG-TEST-0038 | **Fixed** |
| **F-24** | **Low** | Cached GPS coordinates lack TTL & `SECURITY DEFINER` missing `search_path` | `cache_service.dart`, `docs/security/supabase_owasp_hardening.sql` | MASVS-PRIVACY-1, MASVS-CODE-4 | MASWE-0112, MASWE-0085 | MASTG-TEST-0036, MASTG-TEST-0035 | **Fixed** |

---

## 3. Production Release Hardening Runbook

1. **Build obfuscated release APK/AAB:**
   ```bash
   flutter build appbundle --release \
     --obfuscate --split-debug-info=build/debug-info \
     --dart-define-from-file=.env \
     --dart-define=SSL_CERT_PINS="<host>=<sha256_primary>|<sha256_backup>" \
     --dart-define=ANDROID_SIGNING_CERT_SHA256="<release_keystore_sha256_hex>"
   ```
2. **Deploy Supabase Hardening:**
   - Apply `docs/security/supabase_owasp_hardening.sql` in Supabase SQL Editor.
   - Deploy updated `create-midtrans-payment` and `midtrans-webhook` Edge Functions.
   - Proxy `GEMINI_API_KEY` and `OPENWEATHER_API_KEY` behind authenticated Edge Functions so third-party keys are never compiled into client binaries.
