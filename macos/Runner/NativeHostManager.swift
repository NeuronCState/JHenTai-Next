import AVFoundation
import CFNetwork
import Cocoa
import CoreGraphics
import FlutterMacOS
import ImageIO
import JHenTaiNativeUI
import Speech
import SwiftUI
import macos_window_utils

/// Owns the single shared `FlutterEngine` (headless Dart backend) on macOS and
/// dynamically hosts either:
/// - Pure native SwiftUI (`JHenTaiNativeEntryView`) with macOS 26 Liquid Glass
///   window chrome when running on macOS 26+ and `appleVisualStyle == true`
/// - `MacOSWindowUtilsViewController` wrapping a `FlutterViewController`
///   attached to the same engine on `< macOS 26` or when `appleVisualStyle == false`
@MainActor
final class NativeHostManager {
  static let shared = NativeHostManager()

  let engine: FlutterEngine
  private(set) var transport: FlutterBridgeTransport!

  private var isEngineStarted = false
  private var isShutDown = false
  private(set) var isNativeUIMode = false
  private(set) var isSilentModeActive = false
  private(set) var isResidentModeActive = false

  var preventsTerminationOnWindowClose: Bool {
    isSilentModeActive || isResidentModeActive
  }

  private weak var window: NSWindow?
  private var windowUtilsViewController: MacOSWindowUtilsViewController?
  private let silentWindowDelegate = SilentCloseWindowDelegate()
  private let trayController = ResidentTrayController()
  private var statusItem: NSStatusItem?
  private var didRestoreWindowGeometry = false
  private var requestedNativeMode: Bool?
  private var isSwitchingMode = false
  private var proxyChannel: FlutterMethodChannel?
  private var liveTextChannel: FlutterMethodChannel?
  private var imageDecoderChannel: FlutterMethodChannel?
  private var audioDecoderChannel: FlutterMethodChannel?
  private let singleImageSaveDirectory = SingleImageSaveDirectory()
  private var keepAwakeActivity: NSObjectProtocol?

  private var privacyBlurEnabled = false
  private var authOnResumeEnabled = false
  private var privacyBlurView: NSVisualEffectView?
  private var lifecycleObservers: [NSObjectProtocol] = []

  private var flutterDeepLinkChannel: FlutterMethodChannel?
  private var pendingFlutterDeepLinks: [String] = []
  private var geometryNoteTask: Task<Void, Never>?

  var shouldShowPrivacyBlur: Bool {
    isNativeUIMode && !isSilentModeActive && (privacyBlurEnabled || authOnResumeEnabled)
  }

  /// OS 26 gate: major >= 26, same threshold as StyleSetting.isAppleOS26Plus.
  static var supportsNativeUI: Bool {
    guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 else {
      return false
    }
    if #available(macOS 26.0, *) {
      return true
    }
    return false
  }

  private static let useNativeUIDefaultsKey = "jhentai.macos.useNativeAppleUI"
  private static var persistedUseNativeUI: Bool {
    get {
      // Unset means the user has not chosen SwiftUI. Defaulting to true made
      // the first Flutter launch after an upgrade flash the native shell.
      if UserDefaults.standard.object(forKey: useNativeUIDefaultsKey) == nil {
        return false
      }
      return UserDefaults.standard.bool(forKey: useNativeUIDefaultsKey)
    }
    set {
      UserDefaults.standard.set(newValue, forKey: useNativeUIDefaultsKey)
    }
  }

  private init() {
    let project = FlutterDartProject()
    if Self.supportsNativeUI && Self.persistedUseNativeUI {
      project.dartEntrypointArguments = [NativeBridgeChannels.nativeUILaunchArg]
    }
    self.engine = FlutterEngine(
      name: "jhentai_backend",
      project: project,
      allowHeadlessExecution: true
    )
  }

  func startIfNeeded() {
    guard !isEngineStarted else { return }
    isEngineStarted = true

    isNativeUIMode = Self.supportsNativeUI && Self.persistedUseNativeUI

    engine.run(withEntrypoint: nil)

    let bridgeTransport = FlutterBridgeTransport(binaryMessenger: engine.binaryMessenger)
    bridgeTransport.setHostEventHandler { [weak self] type, payload in
      self?.handleBridgeEvent(type: type, payload: payload)
    }
    self.transport = bridgeTransport

    registerPluginsOnce()
    installAppLifecycleObservers()
    registerFlutterDeepLinkChannel()
    captureLaunchGalleryArgument()
  }

  func attach(window: NSWindow) {
    self.window = window
    startIfNeeded()

    if isNativeUIMode, #available(macOS 26.0, *) {
      showNativeSwiftUI(in: window)
    } else {
      showFlutterUI(in: window)
    }
  }

  private func requestMode(native: Bool) {
    guard !isShutDown, !native || Self.supportsNativeUI else { return }
    Self.persistedUseNativeUI = native
    requestedNativeMode = native
    scheduleModeSwitch()
  }

  private func scheduleModeSwitch() {
    guard !isSwitchingMode, requestedNativeMode != nil else { return }
    isSwitchingMode = true

    // A SwiftUI action can still be dispatching through the hosting controller.
    DispatchQueue.main.async { [weak self] in
      self?.applyRequestedMode()
    }
  }

  private func applyRequestedMode() {
    let targetMode = requestedNativeMode
    requestedNativeMode = nil
    guard !isShutDown, let window, let native = targetMode,
          native != isNativeUIMode else {
      isSwitchingMode = false
      return
    }

    isNativeUIMode = native
    Self.persistedUseNativeUI = native
    if native, #available(macOS 26.0, *) {
      showNativeSwiftUI(in: window)
    } else {
      setKeepAwake(false)
      hidePrivacyBlur()
      showFlutterUI(in: window)
    }

    // Flutter window initialization needs registrar.view.window. Acknowledge
    // only after mounting, and keep that controller installed until Dart replies.
    Task { [weak self, transport] in
      defer {
        self?.isSwitchingMode = false
        self?.scheduleModeSwitch()
      }
      guard self?.isShutDown == false else { return }
      do {
        _ = try await transport?.invoke(
          method: "app.setNativeMode",
          arguments: ["enabled": native]
        )
      } catch {
        NSLog("Failed to synchronize the macOS UI mode: %@", String(describing: error))
      }
    }
  }

  private static func trayMenuTitles() -> (show: String, quit: String) {
    let language = Locale.preferredLanguages.first ?? "en"
    if language.hasPrefix("zh") {
      let traditional = ["Hant", "TW", "HK", "MO"].contains { language.contains($0) }
      if traditional && !language.contains("Hans") {
        return ("顯示", "結束")
      }
      return ("显示", "退出")
    }
    switch language.prefix(2) {
    case "ko": return ("표시", "종료")
    case "pt": return ("Mostrar", "Sair")
    case "ru": return ("Показать", "Выйти")
    default: return ("Show", "Quit")
    }
  }

  func shutDown() {
    guard isEngineStarted, !isShutDown else { return }
    isShutDown = true
    requestedNativeMode = nil
    setKeepAwake(false)
    hidePrivacyBlur()
    for observer in lifecycleObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    lifecycleObservers.removeAll()
    engine.viewController = nil
    windowUtilsViewController = nil
    geometryNoteTask?.cancel()
    geometryNoteTask = nil
    flutterDeepLinkChannel?.setMethodCallHandler(nil)
    flutterDeepLinkChannel = nil
    pendingFlutterDeepLinks.removeAll()
    singleImageSaveDirectory.stopAccessing()
    transport?.shutDown()
    engine.shutDownEngine()
  }

  // MARK: - Content ViewController Swapping

  @available(macOS 26.0, *)
  private func showNativeSwiftUI(in window: NSWindow) {
    let windowFrame = window.frame

    if let utilsVC = windowUtilsViewController, window.contentViewController === utilsVC {
      // Remove Flutter titlebar accessories and the toolbar that can retain its view.
      MainFlutterWindowManipulator.reset()
      window.toolbar = nil
    }

    let rootView = JHenTaiNativeEntryView(
      transport: transport,
      readerHooks: makeReaderHooks(),
      onRequestSwitchToFlutter: { [weak self] in
        self?.requestMode(native: false)
      }
    )
    // Give the split view an appearance-aware backing inside the hosting view.
    let hostingVC = NSHostingController(
      rootView: rootView.background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
    )
    window.contentViewController = hostingVC
    window.styleMask.insert(.fullSizeContentView)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.toolbarStyle = .unified
    window.appearance = nil
    window.contentView?.superview?.appearance = nil
    window.backgroundColor = .windowBackgroundColor
    window.isOpaque = true
    window.hasShadow = true
    window.ignoresMouseEvents = false
    window.setFrame(windowFrame, display: true)
    window.invalidateShadow()
    installWindowDelegate(on: window)
  }

  func reopenMainWindowIfNeeded() {
    guard let window else { return }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  // MARK: - Reader Platform Hooks

  private func makeReaderHooks() -> NativeReaderHostHooks {
    NativeReaderHostHooks(
      setKeepAwake: { [weak self] enabled in
        self?.setKeepAwake(enabled)
      },
      setVolumeKeyPagingEnabled: nil,
      toggleFullScreen: { [weak self] in
        self?.window?.toggleFullScreen(nil)
      },
      invokeLiveTextOCR: { filePath in
        try await Self.runLiveTextOCR(filePath: filePath)
      }
    )
  }

  private func setKeepAwake(_ enabled: Bool) {
    if enabled {
      guard keepAwakeActivity == nil else { return }
      keepAwakeActivity = ProcessInfo.processInfo.beginActivity(
        options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
        reason: "Reading gallery in JHenTai-Next"
      )
    } else if let activity = keepAwakeActivity {
      ProcessInfo.processInfo.endActivity(activity)
      keepAwakeActivity = nil
    }
  }

  private static func runLiveTextOCR(filePath: String) async throws -> String {
    let response = try await Task.detached(priority: .userInitiated) {
      try await LiveTextOCR.recognize(arguments: [
        "path": filePath,
        "automaticallyDetectsLanguage": true,
      ])
    }.value
    let lines = response["lines"] as? [[String: Any]] ?? []
    return lines.compactMap { $0["text"] as? String }.joined(separator: "\n")
  }

  private func showFlutterUI(in window: NSWindow) {
    transport?.clearPendingLocalEvents()
    let windowFrame = window.frame

    window.toolbar = nil
    window.toolbarStyle = .automatic
    window.appearance = nil

    if let utilsVC = windowUtilsViewController {
      window.contentViewController = utilsVC
    } else {
      // Keep the engine's implicit Flutter view alive across host swaps.
      let fvc = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
      let utilsVC = MacOSWindowUtilsViewController(flutterViewController: fvc)
      windowUtilsViewController = utilsVC
      window.contentViewController = utilsVC
      MainFlutterWindowManipulator.start(mainFlutterWindow: window)
    }

    window.contentView?.superview?.appearance = nil
    window.styleMask.insert(.fullSizeContentView)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isOpaque = false
    window.backgroundColor = .clear
    window.setFrame(windowFrame, display: true)
    window.invalidateShadow()
    installWindowDelegate(on: window)
    // Hand the window back to window_manager while Flutter owns the window.
    // A later SwiftUI switch captures it again via installWindowDelegate.
    if let forwarded = silentWindowDelegate.forwardedDelegate {
      window.delegate = forwarded
      silentWindowDelegate.forwardedDelegate = nil
    }
    updateHostTray()
  }

  // MARK: - Privacy Blur & Deep Links

  private func installAppLifecycleObservers() {
    guard lifecycleObservers.isEmpty else { return }
    let resignObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willResignActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.showPrivacyBlur()
      }
    }
    let activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.hidePrivacyBlur()
      }
    }
    lifecycleObservers = [resignObserver, activeObserver]
  }

  private func captureLaunchGalleryArgument() {
    // Flutter desktop consumes -g/--gallery itself via launchArguments
    // (home_page.dart _initLaunchArguments). Do not route it twice through
    // the Flutter deep-link channel in Flutter UI mode.
    guard isNativeUIMode else { return }
    let args = CommandLine.arguments
    guard let idx = args.firstIndex(of: "-g"), idx + 1 < args.count else { return }
    let raw = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty, let url = URL(string: raw) else { return }
    handleIncomingURL(url)
  }

  func showPrivacyBlur() {
    guard shouldShowPrivacyBlur, let contentView = window?.contentView else { return }
    guard privacyBlurView == nil else { return }

    let blurView = NSVisualEffectView(frame: contentView.bounds)
    blurView.autoresizingMask = [.width, .height]
    blurView.blendingMode = .withinWindow
    blurView.material = .hudWindow
    blurView.state = .active
    contentView.addSubview(blurView, positioned: .above, relativeTo: nil)
    privacyBlurView = blurView
  }

  func hidePrivacyBlur() {
    privacyBlurView?.removeFromSuperview()
    privacyBlurView = nil
  }

  func handleIncomingURL(_ url: URL) {
    guard isNativeUIMode else {
      forwardDeepLinkToFlutter(url)
      return
    }
    let urlString = url.absoluteString
    transport?.emitLocalEvent(type: "app.openUrl", payload: ["url": urlString])
  }

  /// Flutter UI mode has no SwiftUI `JHenTaiBridgeClient` subscriber. Forward
  /// URL deliveries to the Dart-side Flutter deep-link handler instead of
  /// buffering them in the SwiftUI event channel (where they would be replayed
  /// as stale links on some later SwiftUI switch).
  private func enqueueFlutterDeepLink(_ urlString: String) {
    guard !pendingFlutterDeepLinks.contains(urlString) else { return }
    if pendingFlutterDeepLinks.count >= 8 {
      pendingFlutterDeepLinks.removeFirst()
    }
    pendingFlutterDeepLinks.append(urlString)
  }

  /// Queue only while Dart has no handler. Once the channel exists, deliver
  /// once via `openUrl` and queue only if that delivery was not handled.
  /// Queuing and invoking together replayed the same cold-start URL.
  private func forwardDeepLinkToFlutter(_ url: URL) {
    let urlString = url.absoluteString
    guard let channel = flutterDeepLinkChannel else {
      enqueueFlutterDeepLink(urlString)
      return
    }
    channel.invokeMethod("openUrl", arguments: urlString) { [weak self] result in
      let handled = (result as? Bool) ?? (result as? NSNumber)?.boolValue ?? false
      guard !handled else { return }
      Task { @MainActor [weak self] in
        self?.enqueueFlutterDeepLink(urlString)
      }
    }
  }

  /// Dart calls `takePendingDeepLinks` once its method-call handler is ready;
  /// this returns host-queued URLs (for example an iOS cold-start URL) without
  /// ever exposing them to the SwiftUI event stream.
  private func registerFlutterDeepLinkChannel() {
    guard flutterDeepLinkChannel == nil else { return }
    let channel = FlutterMethodChannel(
      name: "jhentai/flutter_deep_link",
      binaryMessenger: engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "takePendingDeepLinks" {
        Task { @MainActor [weak self] in
          let pending = self?.pendingFlutterDeepLinks ?? []
          self?.pendingFlutterDeepLinks.removeAll()
          result(pending)
        }
        return
      }
      result(FlutterMethodNotImplemented)
    }
    flutterDeepLinkChannel = channel
  }

  private func refreshSecurityFlags() {
    Task { [weak self, transport] in
      guard let box = try? await transport?.invoke(
        method: "settings.getSnapshot",
        arguments: [:]
      ),
      let snapshot = box.value as? [String: Any],
      let security = snapshot["security"] as? [String: Any] else {
        return
      }
      let enableBlur = security["enableBlur"] as? Bool
      let enableAuthOnResume = security["enableAuthOnResume"] as? Bool
      await MainActor.run {
        if let enableBlur { self?.privacyBlurEnabled = enableBlur }
        if let enableAuthOnResume { self?.authOnResumeEnabled = enableAuthOnResume }
      }
    }
  }

  // MARK: - Bridge Events

  private static func resolveUseNativeUI(from payload: [String: Any]) -> Bool? {
    if let useNative = payload["useNativeAppleUI"] as? Bool {
      return useNative
    }
    if let bootstrap = payload["bootstrapState"] as? [String: Any],
       let useNative = bootstrap["useNativeAppleUI"] as? Bool {
      return useNative
    }
    return payload["appleVisualStyle"] as? Bool
  }

  private func handleBridgeEvent(type: String, payload: [String: Any]) {
    switch type {
    case "engine.ready":
      if let enableAuthOnResume = payload["enableAuthOnResume"] as? Bool {
        authOnResumeEnabled = enableAuthOnResume
      } else {
        authOnResumeEnabled = false
      }
      if let enableBlur = payload["enableBlur"] as? Bool {
        privacyBlurEnabled = enableBlur
      }
      refreshSecurityFlags()
      applyBootstrapChrome(from: payload)
      if let useNative = Self.resolveUseNativeUI(from: payload) {
        Self.persistedUseNativeUI = useNative
        requestMode(native: useNative)
      }
    case "settings.changed":
      let section = payload["section"] as? String
      let key = payload["key"] as? String
      if section == "advanced", key == "lanStayResident",
         let resident = (payload["lanStayResident"] as? Bool) ?? (payload["value"] as? Bool) {
        isResidentModeActive = resident
        updateHostTray()
      } else if section == "style",
         key == "appleVisualStyle" || key == "preferNativeAppleUI",
         let useNative = Self.resolveUseNativeUI(from: payload) {
        requestMode(native: useNative)
      } else if section == "security" {
        if let enableBlur = payload["enableBlur"] as? Bool {
          privacyBlurEnabled = enableBlur
        } else if key == "enableBlur", let enabled = payload["value"] as? Bool {
          privacyBlurEnabled = enabled
        }
        if let enableAuthOnResume = payload["enableAuthOnResume"] as? Bool {
          authOnResumeEnabled = enableAuthOnResume
        } else if key == "enableAuthOnResume", let enabled = payload["value"] as? Bool {
          authOnResumeEnabled = enabled
        }
      }
    case "lan.silentModeChanged":
      if let enabled = payload["enabled"] as? Bool {
        isSilentModeActive = enabled
        updateHostTray()
      }
    default:
      break
    }
  }

  // MARK: - Plugin Registration

  private func registerPluginsOnce() {
    RegisterGeneratedPlugins(registry: engine)
    registerSystemProxyChannel()
    registerLiveTextChannel()
    registerImageDecoderChannel()
    registerAudioDecoderChannel()
    singleImageSaveDirectory.register(messenger: engine.binaryMessenger) { [weak self] in self?.window }
  }

  private func registerSystemProxyChannel() {
    let channel = FlutterMethodChannel(
      name: "jhentai/system_proxy",
      binaryMessenger: engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "read" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue()
        as? [String: Any] else {
        result(FlutterError(code: "PROXY_SETTINGS_UNAVAILABLE", message: nil, details: nil))
        return
      }
      let keys = [
        "HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy",
        "HTTPSPort", "SOCKSEnable", "SOCKSProxy", "SOCKSPort", "ExceptionsList",
        "ExcludeSimpleHostnames", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable",
      ]
      result(settings.filter { keys.contains($0.key) })
    }
    proxyChannel = channel
  }

  private func registerLiveTextChannel() {
    let channel = FlutterMethodChannel(
      name: LiveTextOCR.channelName,
      binaryMessenger: engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "recognizeText":
        guard let args = call.arguments as? [String: Any] else {
          result(FlutterMethodNotImplemented)
          return
        }
        Task.detached(priority: .userInitiated) {
          do {
            let response = try await LiveTextOCR.recognize(arguments: args)
            DispatchQueue.main.async { result(response) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(
                code: "OCR_FAILED",
                message: error.localizedDescription,
                details: nil
              ))
            }
          }
        }
      case "translateText":
        guard let args = call.arguments as? [String: Any] else {
          result(FlutterMethodNotImplemented)
          return
        }
        Task {
          do {
            let response = try await LiveTextOCR.translate(arguments: args)
            await MainActor.run { result(response) }
          } catch {
            let nsError = error as NSError
            let code: String
            if nsError.domain == "LiveTextOCR" && nsError.code == 11 {
              code = "TRANSLATION_UNAVAILABLE"
            } else if nsError.domain == "LiveTextOCR" && nsError.code == 13 {
              code = "TRANSLATION_NOT_INSTALLED"
            } else {
              code = "TRANSLATION_FAILED"
            }
            await MainActor.run {
              result(FlutterError(
                code: code,
                message: nsError.localizedDescription,
                details: nil
              ))
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    liveTextChannel = channel
  }

  private func registerImageDecoderChannel() {
    let channel = FlutterMethodChannel(
      name: "jhentai/native_image_decoder",
      binaryMessenger: engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "decodeRgb",
            let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            !path.isEmpty else {
        result(FlutterMethodNotImplemented)
        return
      }
      let maxLongEdge = (args["maxLongEdge"] as? NSNumber)?.intValue
      DispatchQueue.global(qos: .userInitiated).async {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
          DispatchQueue.main.async {
            result(FlutterError(code: "DECODE_FAILED", message: "Cannot open image source", details: nil))
          }
          return
        }
        var origW = 0
        var origH = 0
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
          let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
          let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
          let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
          if (5...8).contains(orientation) {
            origW = h
            origH = w
          } else {
            origW = w
            origH = h
          }
        }
        let maxOrigEdge = max(origW, origH)
        let cgImage: CGImage?
        if let cap = maxLongEdge, cap > 0, maxOrigEdge > cap {
          let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: cap,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
          ]
          cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else if maxOrigEdge > 0 {
          let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxOrigEdge,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
          ]
          cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        } else {
          cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image = cgImage else {
          DispatchQueue.main.async {
            result(FlutterError(code: "DECODE_FAILED", message: "Cannot decode image", details: nil))
          }
          return
        }
        let width = image.width
        let height = image.height
        if origW == 0 || origH == 0 {
          origW = width
          origH = height
        }
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drew = rgba.withUnsafeMutableBytes { raw -> Bool in
          guard let ctx = CGContext(
            data: raw.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
          ) else {
            return false
          }
          ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
          return true
        }
        guard drew else {
          DispatchQueue.main.async {
            result(FlutterError(code: "DECODE_FAILED", message: "Cannot render CGContext", details: nil))
          }
          return
        }
        let pixelCount = width * height
        var rgbData = Data(count: pixelCount * 3)
        var alphaData = Data(count: pixelCount)
        var hasAlpha = false
        rgbData.withUnsafeMutableBytes { rgbRaw in
          alphaData.withUnsafeMutableBytes { alphaRaw in
            let rgbPtr = rgbRaw.bindMemory(to: UInt8.self)
            let alphaPtr = alphaRaw.bindMemory(to: UInt8.self)
            for i in 0..<pixelCount {
              let src = i * 4
              let a = rgba[src + 3]
              alphaPtr[i] = a
              let dst = i * 3
              if a == 255 {
                rgbPtr[dst] = rgba[src]
                rgbPtr[dst + 1] = rgba[src + 1]
                rgbPtr[dst + 2] = rgba[src + 2]
              } else if a == 0 {
                hasAlpha = true
                rgbPtr[dst] = 0
                rgbPtr[dst + 1] = 0
                rgbPtr[dst + 2] = 0
              } else {
                hasAlpha = true
                let af = Int(a)
                rgbPtr[dst] = UInt8(min(255, (Int(rgba[src]) * 255 + af / 2) / af))
                rgbPtr[dst + 1] = UInt8(min(255, (Int(rgba[src + 1]) * 255 + af / 2) / af))
                rgbPtr[dst + 2] = UInt8(min(255, (Int(rgba[src + 2]) * 255 + af / 2) / af))
              }
            }
          }
        }
        let payload: [String: Any] = [
          "width": width,
          "height": height,
          "originalWidth": origW,
          "originalHeight": origH,
          "rgb": FlutterStandardTypedData(bytes: rgbData),
          "alpha": hasAlpha ? FlutterStandardTypedData(bytes: alphaData) : NSNull(),
        ]
        DispatchQueue.main.async {
          result(payload)
        }
      }
    }
    imageDecoderChannel = channel
  }

  private func registerAudioDecoderChannel() {
    let channel = FlutterMethodChannel(
      name: "jhentai/native_audio_decoder",
      binaryMessenger: engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      if call.method == "transcribeSpeech" {
        guard let args = call.arguments as? [String: Any],
              let path = args["path"] as? String,
              !path.isEmpty else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing audio path", details: nil))
          return
        }
        let localeId = args["locale"] as? String
        Self.transcribeSpeechOnDevice(path: path, localeId: localeId, result: result)
        return
      }
      guard call.method == "decodePcm16k",
            let args = call.arguments as? [String: Any],
            let path = args["path"] as? String,
            !path.isEmpty else {
        result(FlutterMethodNotImplemented)
        return
      }
      let maxSeconds = (args["maxSeconds"] as? NSNumber)?.doubleValue ?? 30.0
      let maxFrames = AVAudioFrameCount(max(1, Int(maxSeconds * 16000.0)))
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
          guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
          ), let converter = AVAudioConverter(from: file.processingFormat, to: targetFormat) else {
            DispatchQueue.main.async {
              result(FlutterError(code: "DECODE_FAILED", message: "Cannot initialize AVAudioConverter", details: nil))
            }
            return
          }
          var samples = [Float]()
          samples.reserveCapacity(min(Int(maxFrames), 480000))
          let inChunk: AVAudioFrameCount = 8192
          let outChunk: AVAudioFrameCount = 8192
          guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: inChunk),
                let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outChunk) else {
            DispatchQueue.main.async {
              result(FlutterError(code: "DECODE_FAILED", message: "Cannot allocate PCM buffer", details: nil))
            }
            return
          }
          var eof = false
          while samples.count < Int(maxFrames) {
            var convertError: NSError?
            let status = converter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
              if eof {
                outStatus.pointee = .endOfStream
                return nil
              }
              do {
                try file.read(into: inputBuffer, frameCount: inChunk)
                if inputBuffer.frameLength == 0 {
                  eof = true
                  outStatus.pointee = .endOfStream
                  return nil
                }
                outStatus.pointee = .haveData
                return inputBuffer
              } catch {
                eof = true
                outStatus.pointee = .endOfStream
                return nil
              }
            }
            if let convertError {
              throw convertError
            }
            let produced = Int(outputBuffer.frameLength)
            if produced > 0, let channelData = outputBuffer.floatChannelData?[0] {
              let remaining = Int(maxFrames) - samples.count
              let take = min(produced, remaining)
              samples.append(contentsOf: UnsafeBufferPointer(start: channelData, count: take))
            }
            if status == .endOfStream || status == .error || (eof && produced == 0) {
              break
            }
          }
          let data = samples.withUnsafeBytes { Data($0) }
          let typed = FlutterStandardTypedData(float32: data)
          DispatchQueue.main.async {
            result(typed)
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "DECODE_FAILED", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
    audioDecoderChannel = channel
  }

  private static func transcribeSpeechOnDevice(
    path: String,
    localeId: String?,
    result: @escaping FlutterResult
  ) {
    let lock = NSLock()
    var replied = false
    let replyOnce: (Any?) -> Void = { payload in
      lock.lock()
      let shouldReply = !replied
      replied = true
      lock.unlock()
      guard shouldReply else { return }
      DispatchQueue.main.async {
        result(payload)
      }
    }

    let startRecognition: () -> Void = {
      let locale = localeId.flatMap { $0.isEmpty ? nil : Locale(identifier: $0) } ?? Locale.current
      guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer() else {
        replyOnce(FlutterError(code: "SPEECH_UNAVAILABLE", message: "Speech recognizer unavailable for locale", details: nil))
        return
      }
      guard recognizer.isAvailable else {
        replyOnce(FlutterError(code: "SPEECH_UNAVAILABLE", message: "Speech recognizer is not currently available", details: nil))
        return
      }
      guard recognizer.supportsOnDeviceRecognition else {
        replyOnce(FlutterError(code: "ON_DEVICE_UNSUPPORTED", message: "On-device speech recognition is not supported for \(recognizer.locale.identifier)", details: nil))
        return
      }
      let request = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: path))
      request.requiresOnDeviceRecognition = true
      request.shouldReportPartialResults = false
      var activeTask: SFSpeechRecognitionTask?
      let cancelActiveTask: () -> Void = {
        lock.lock()
        let task = activeTask
        activeTask = nil
        lock.unlock()
        task?.cancel()
      }
      let task = recognizer.recognitionTask(with: request) { recognitionResult, error in
        if let error {
          replyOnce(FlutterError(code: "SPEECH_FAILED", message: error.localizedDescription, details: nil))
          cancelActiveTask()
          return
        }
        guard let recognitionResult, recognitionResult.isFinal else { return }
        let bestText = recognitionResult.bestTranscription.formattedString
        replyOnce([
          "text": bestText,
          "language": recognizer.locale.identifier,
        ])
        lock.lock()
        activeTask = nil
        lock.unlock()
      }
      lock.lock()
      activeTask = task
      lock.unlock()
      DispatchQueue.global().asyncAfter(deadline: .now() + 30.0) {
        lock.lock()
        let alreadyReplied = replied
        lock.unlock()
        guard !alreadyReplied else { return }
        cancelActiveTask()
        replyOnce(FlutterError(code: "SPEECH_TIMEOUT", message: "On-device speech recognition timed out", details: nil))
      }
    }

    let status = SFSpeechRecognizer.authorizationStatus()
    switch status {
    case .authorized:
      startRecognition()
    case .notDetermined:
      SFSpeechRecognizer.requestAuthorization { newStatus in
        if newStatus == .authorized {
          DispatchQueue.main.async { startRecognition() }
        } else {
          replyOnce(FlutterError(code: "SPEECH_DENIED", message: "Speech recognition permission was denied", details: nil))
        }
      }
    default:
      replyOnce(FlutterError(code: "SPEECH_DENIED", message: "Speech recognition permission is not authorized", details: nil))
    }
  }
}

extension NativeHostManager {
  fileprivate func installWindowDelegate(on window: NSWindow) {
    let current = window.delegate
    if let current, current !== silentWindowDelegate {
      silentWindowDelegate.forwardedDelegate = current
    }
    if window.delegate !== silentWindowDelegate {
      window.delegate = silentWindowDelegate
    }
  }

  /// Saves native window geometry after a short quiet period. `windowDidResize`
  /// fires continuously during live resize and also fires after a green-button
  /// zoom, which is the only signal that captures maximize state.
  fileprivate func scheduleNativeWindowGeometryNote() {
    geometryNoteTask?.cancel()
    geometryNoteTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 350_000_000)
      guard !Task.isCancelled else { return }
      self?.noteNativeWindowGeometry()
    }
  }

  fileprivate func updateHostTray() {
    let showHostTray = isNativeUIMode
      && preventsTerminationOnWindowClose
      && silentWindowDelegate.forwardedDelegate == nil
    if showHostTray {
      guard statusItem == nil else { return }
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      item.button?.image = NSImage(
        systemSymbolName: "books.vertical",
        accessibilityDescription: "JHenTai-Next"
      )
      let trayTitles = Self.trayMenuTitles()
      let menu = NSMenu()
      let showItem = NSMenuItem(
        title: trayTitles.show,
        action: #selector(ResidentTrayController.showWindow(_:)),
        keyEquivalent: ""
      )
      showItem.target = trayController
      let quitItem = NSMenuItem(
        title: trayTitles.quit,
        action: #selector(ResidentTrayController.quit(_:)),
        keyEquivalent: "q"
      )
      quitItem.target = trayController
      menu.addItem(showItem)
      menu.addItem(.separator())
      menu.addItem(quitItem)
      item.menu = menu
      statusItem = item
    } else if let statusItem {
      NSStatusBar.system.removeStatusItem(statusItem)
      self.statusItem = nil
    }
  }

  fileprivate func applyBootstrapChrome(from payload: [String: Any]) {
    if let silent = payload["silentModeActive"] as? Bool {
      isSilentModeActive = silent
    }
    if let resident = payload["residentTray"] as? Bool {
      isResidentModeActive = resident
    }
    updateHostTray()
    restoreWindowGeometryIfNeeded(from: payload)
  }

  fileprivate func restoreWindowGeometryIfNeeded(from payload: [String: Any]) {
    guard isNativeUIMode, !didRestoreWindowGeometry, let window else { return }
    didRestoreWindowGeometry = true
    if payload["windowFullScreen"] as? Bool == true {
      if !window.styleMask.contains(.fullScreen) {
        window.toggleFullScreen(nil)
      }
      return
    }
    if payload["windowMaximized"] as? Bool == true {
      if !window.isZoomed {
        window.zoom(nil)
      }
      return
    }
    guard let width = Self.cgFloatValue(payload["windowWidth"]),
          let height = Self.cgFloatValue(payload["windowHeight"]),
          width >= 480, height >= 320 else { return }
    var frame = window.frame
    let dx = width - frame.size.width
    let dy = height - frame.size.height
    frame.size.width = width
    frame.size.height = height
    frame.origin.x -= dx / 2
    frame.origin.y -= dy / 2
    window.setFrame(frame, display: true)
  }

  fileprivate func noteNativeWindowGeometry() {
    guard isNativeUIMode, let window, let transport else { return }
    let frame = window.frame
    let maximized = window.isZoomed
    let fullScreen = window.styleMask.contains(.fullScreen)
    Task {
      _ = try? await transport.invoke(
        method: "app.saveWindowGeometry",
        arguments: [
          "width": Double(frame.size.width),
          "height": Double(frame.size.height),
          "maximized": maximized,
          "fullScreen": fullScreen,
        ]
      )
    }
  }

  fileprivate static func cgFloatValue(_ value: Any?) -> CGFloat? {
    if let number = value as? NSNumber {
      return CGFloat(number.doubleValue)
    }
    return nil
  }
}

@MainActor
private final class ResidentTrayController: NSObject {
  @objc func showWindow(_ sender: Any?) {
    NativeHostManager.shared.reopenMainWindowIfNeeded()
  }

  @objc func quit(_ sender: Any?) {
    NSApp.terminate(nil)
  }
}

@MainActor
private final class SilentCloseWindowDelegate: NSObject, NSWindowDelegate {
  weak var forwardedDelegate: NSWindowDelegate?

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if NativeHostManager.shared.preventsTerminationOnWindowClose {
      sender.orderOut(nil)
      return false
    }
    if let forwarded = forwardedDelegate, forwarded.responds(to: #selector(windowShouldClose(_:))) {
      return forwarded.windowShouldClose?(sender) ?? true
    }
    return true
  }

  func windowWillClose(_ notification: Notification) {
    forwardedDelegate?.windowWillClose?(notification)
  }

  func windowDidResize(_ notification: Notification) {
    forwardedDelegate?.windowDidResize?(notification)
    NativeHostManager.shared.scheduleNativeWindowGeometryNote()
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    forwardedDelegate?.windowDidEndLiveResize?(notification)
    NativeHostManager.shared.noteNativeWindowGeometry()
  }

  func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
    NativeHostManager.shared.scheduleNativeWindowGeometryNote()
    if let forwarded = forwardedDelegate, forwarded.responds(to: #selector(windowShouldZoom(_:toFrame:))) {
      return forwarded.windowShouldZoom?(window, toFrame: newFrame) ?? true
    }
    return true
  }

  func windowWillMove(_ notification: Notification) {
    forwardedDelegate?.windowWillMove?(notification)
  }

  func windowDidMove(_ notification: Notification) {
    forwardedDelegate?.windowDidMove?(notification)
  }

  func windowDidBecomeKey(_ notification: Notification) {
    forwardedDelegate?.windowDidBecomeKey?(notification)
  }

  func windowDidResignKey(_ notification: Notification) {
    forwardedDelegate?.windowDidResignKey?(notification)
  }

  func windowDidBecomeMain(_ notification: Notification) {
    forwardedDelegate?.windowDidBecomeMain?(notification)
  }

  func windowDidResignMain(_ notification: Notification) {
    forwardedDelegate?.windowDidResignMain?(notification)
  }

  func windowDidMiniaturize(_ notification: Notification) {
    forwardedDelegate?.windowDidMiniaturize?(notification)
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    forwardedDelegate?.windowDidDeminiaturize?(notification)
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    forwardedDelegate?.windowDidEnterFullScreen?(notification)
    NativeHostManager.shared.noteNativeWindowGeometry()
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    forwardedDelegate?.windowDidExitFullScreen?(notification)
    NativeHostManager.shared.noteNativeWindowGeometry()
  }
}
