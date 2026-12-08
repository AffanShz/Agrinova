import Flutter
import UIKit
import MachO

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var privacyOverlayView: UIVisualEffectView?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    if let controller = window?.rootViewController as? FlutterViewController {
      let securityChannel = FlutterMethodChannel(
        name: "com.agrinova.app/security",
        binaryMessenger: controller.binaryMessenger
      )
      securityChannel.setMethodCallHandler { [weak self] call, result in
        if call.method == "checkDeviceIntegrity" {
          result(self?.collectDeviceIntegrity() ?? [:])
        } else if call.method == "setSecureScreen" {
          result(true)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func applicationWillResignActive(_ application: UIApplication) {
    super.applicationWillResignActive(application)
    guard privacyOverlayView == nil, let targetWindow = window else { return }
    let blur = UIBlurEffect(style: .regular)
    let blurView = UIVisualEffectView(effect: blur)
    blurView.frame = targetWindow.bounds
    blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    targetWindow.addSubview(blurView)
    privacyOverlayView = blurView
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    privacyOverlayView?.removeFromSuperview()
    privacyOverlayView = nil
  }

  private func collectDeviceIntegrity() -> [String: Any] {
    var threats: [String] = []

    let isJailbroken = checkJailbreakIndicators()
    if isJailbroken { threats.append("jailbroken_device") }

    let isDebuggerAttached = checkDebuggerAttached()
    if isDebuggerAttached { threats.append("debugger_attached") }

    let isHookingDetected = checkHookingDylibs()
    if isHookingDetected { threats.append("hooking_framework") }

    #if targetEnvironment(simulator)
    let isEmulator = true
    threats.append("emulator")
    #else
    let isEmulator = false
    #endif

    #if DEBUG
    let isDebuggableBuild = true
    threats.append("debuggable_build")
    #else
    let isDebuggableBuild = false
    #endif

    return [
      "isRooted": isJailbroken,
      "isDebuggerAttached": isDebuggerAttached,
      "isHookingDetected": isHookingDetected,
      "isEmulator": isEmulator,
      "isDebuggableBuild": isDebuggableBuild,
      "signingCertSha256": "",
      "threats": threats
    ]
  }

  private func checkJailbreakIndicators() -> Bool {
    #if targetEnvironment(simulator)
    return false
    #else
    let paths = [
      "/Applications/Cydia.app",
      "/Library/MobileSubstrate/MobileSubstrate.dylib",
      "/bin/bash",
      "/usr/sbin/sshd",
      "/etc/apt",
      "/private/var/lib/apt/"
    ]
    for path in paths {
      if FileManager.default.fileExists(atPath: path) {
        return true
      }
    }
    let testPath = "/private/agrinova_jb_test.txt"
    do {
      try "test".write(toFile: testPath, atomically: true, encoding: .utf8)
      try? FileManager.default.removeItem(atPath: testPath)
      return true
    } catch {
      return false
    }
    #endif
  }

  private func checkDebuggerAttached() -> Bool {
    var info = kinfo_proc()
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    var size = MemoryLayout<kinfo_proc>.stride
    let junk = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
    if junk != 0 { return false }
    return (info.kp_proc.p_flag & P_TRACED) != 0
  }

  private func checkHookingDylibs() -> Bool {
    let suspicious = ["frida", "cynject", "mobilesubstrate", "substrate", "libhooker"]
    let count = _dyld_image_count()
    for i in 0..<count {
      if let namePtr = _dyld_get_image_name(i) {
        let name = String(cString: namePtr).lowercased()
        for keyword in suspicious {
          if name.contains(keyword) { return true }
        }
      }
    }
    return false
  }
}
