import CFNetwork
import Cocoa
import FlutterMacOS
import JHenTaiNativeUI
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

  private weak var window: NSWindow?
  private var windowUtilsViewController: MacOSWindowUtilsViewController?
  private let silentWindowDelegate = SilentCloseWindowDelegate()
  private var requestedNativeMode: Bool?
  private var isSwitchingMode = false
  private var proxyChannel: FlutterMethodChannel?
  private var liveTextChannel: FlutterMethodChannel?
  private let singleImageSaveDirectory = SingleImageSaveDirectory()
  private var keepAwakeActivity: NSObjectProtocol?

  private var privacyBlurEnabled = false
  private var authOnResumeEnabled = false
  private var privacyBlurView: NSVisualEffectView?
  private var lifecycleObservers: [NSObjectProtocol] = []

  private var deepLinkContinuation: AsyncStream<String>.Continuation?
  private var pendingDeepLinkURLs: [String] = []

  var shouldShowPrivacyBlur: Bool {
    isNativeUIMode && !isSilentModeActive && (privacyBlurEnabled || authOnResumeEnabled)
  }

  static var supportsNativeUI: Bool {
    if #available(macOS 26.0, *) {
      return true
    }
    return false
  }

  private init() {
    let project = FlutterDartProject()
    if Self.supportsNativeUI {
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

    isNativeUIMode = Self.supportsNativeUI

    engine.run(withEntrypoint: nil)

    let bridgeTransport = FlutterBridgeTransport(binaryMessenger: engine.binaryMessenger)
    bridgeTransport.setHostEventHandler { [weak self] type, payload in
      self?.handleBridgeEvent(type: type, payload: payload)
    }
    self.transport = bridgeTransport

    registerPluginsOnce()
    installAppLifecycleObservers()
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
    singleImageSaveDirectory.stopAccessing()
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
    window.delegate = silentWindowDelegate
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
    window.delegate = silentWindowDelegate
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
    let urlString = url.absoluteString
    if let continuation = deepLinkContinuation {
      continuation.yield(urlString)
    } else {
      if pendingDeepLinkURLs.count >= 8 {
        pendingDeepLinkURLs.removeFirst()
      }
      pendingDeepLinkURLs.append(urlString)
    }
    transport?.emitLocalEvent(type: "app.openUrl", payload: ["url": urlString])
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
      if let useNative = Self.resolveUseNativeUI(from: payload) {
        requestMode(native: useNative)
      }
    case "settings.changed":
      let section = payload["section"] as? String
      let key = payload["key"] as? String
      if section == "style",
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
}

@MainActor
private final class SilentCloseWindowDelegate: NSObject, NSWindowDelegate {
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if NativeHostManager.shared.isSilentModeActive {
      sender.orderOut(nil)
      return false
    }
    return true
  }
}
