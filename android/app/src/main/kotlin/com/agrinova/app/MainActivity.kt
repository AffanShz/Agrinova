package com.agrinova.app

import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Debug
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.security.MessageDigest

class MainActivity : FlutterActivity() {
    companion object {
        private const val SECURITY_CHANNEL = "com.agrinova.app/security"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // MASVS-STORAGE-2 / MASWE-0005 / MASTG-TEST-0013:
        // Prevent task-switcher snapshots, screenshots, and screen recording.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        // MASVS-PLATFORM-1 / MASWE-0069 / MASTG-TEST-0030:
        // Protect against tapjacking and overlay attacks.
        window.decorView.filterTouchesWhenObscured = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            window.setHideOverlayWindows(true)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SECURITY_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkDeviceIntegrity" -> result.success(collectDeviceIntegrity())
                "setSecureScreen" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                    }
                    result.success(enabled)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun collectDeviceIntegrity(): Map<String, Any> {
        val threats = mutableListOf<String>()

        val isRooted = checkRootIndicators()
        if (isRooted) threats.add("rooted_device")

        val isDebuggerAttached = Debug.isDebuggerConnected() || Debug.waitingForDebugger()
        if (isDebuggerAttached) threats.add("debugger_attached")

        val isHookingDetected = checkHookingIndicators()
        if (isHookingDetected) threats.add("hooking_framework")

        val isEmulator = checkEmulatorIndicators()
        if (isEmulator) threats.add("emulator")

        val isDebuggableBuild = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (isDebuggableBuild) threats.add("debuggable_build")

        val signingCertSha256 = getSigningCertSha256()

        return mapOf(
            "isRooted" to isRooted,
            "isDebuggerAttached" to isDebuggerAttached,
            "isHookingDetected" to isHookingDetected,
            "isEmulator" to isEmulator,
            "isDebuggableBuild" to isDebuggableBuild,
            "signingCertSha256" to signingCertSha256,
            "threats" to threats
        )
    }

    private fun checkRootIndicators(): Boolean {
        val buildTags = Build.TAGS
        if (buildTags != null && buildTags.contains("test-keys")) {
            return true
        }
        val suspiciousPaths = arrayOf(
            "/system/app/Superuser.apk",
            "/sbin/su",
            "/system/bin/su",
            "/system/xbin/su",
            "/data/local/xbin/su",
            "/data/local/bin/su",
            "/system/sd/xbin/su",
            "/system/bin/failsafe/su",
            "/data/local/su",
            "/su/bin/su",
            "/data/adb/magisk",
            "/sbin/.magisk"
        )
        for (path in suspiciousPaths) {
            if (File(path).exists()) return true
        }
        return false
    }

    private fun checkHookingIndicators(): Boolean {
        val hookKeywords = arrayOf("frida", "xposed", "lsposed", "substrate", "edxposed")
        try {
            BufferedReader(InputStreamReader(File("/proc/self/maps").inputStream())).use { reader ->
                var line: String?
                while (reader.readLine().also { line = it } != null) {
                    val lower = line!!.lowercase()
                    for (keyword in hookKeywords) {
                        if (lower.contains(keyword)) return true
                    }
                }
            }
        } catch (_: Exception) {
            // /proc/self/maps may be restricted; ignore safely
        }
        return false
    }

    private fun checkEmulatorIndicators(): Boolean {
        val fingerprint = Build.FINGERPRINT.lowercase()
        val model = Build.MODEL.lowercase()
        val brand = Build.BRAND.lowercase()
        val device = Build.DEVICE.lowercase()
        val product = Build.PRODUCT.lowercase()
        val hardware = Build.HARDWARE.lowercase()
        return fingerprint.startsWith("generic") ||
            fingerprint.startsWith("unknown") ||
            model.contains("google_sdk") ||
            model.contains("emulator") ||
            model.contains("android sdk built for x86") ||
            hardware.contains("goldfish") ||
            hardware.contains("ranchu") ||
            (brand.startsWith("generic") && device.startsWith("generic")) ||
            product.contains("sdk_gphone") ||
            product.contains("vbox86p")
    }

    @Suppress("DEPRECATION")
    private fun getSigningCertSha256(): String {
        return try {
            val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val info = packageManager.getPackageInfo(
                    packageName,
                    PackageManager.GET_SIGNING_CERTIFICATES
                )
                val signingInfo = info.signingInfo
                if (signingInfo == null) {
                    emptyArray()
                } else if (signingInfo.hasMultipleSigners()) {
                    signingInfo.apkContentsSigners
                } else {
                    signingInfo.signingCertificateHistory
                }
            } else {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.GET_SIGNATURES
                ).signatures ?: emptyArray()
            }
            if (signatures.isEmpty()) return ""
            val digest = MessageDigest.getInstance("SHA-256")
            val hash = digest.digest(signatures[0].toByteArray())
            hash.joinToString("") { "%02x".format(it) }
        } catch (_: Exception) {
            ""
        }
    }
}
