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

  private weak var window: NSWindow?
  private var flutterViewController: FlutterViewController?
  private var windowUtilsViewController: MacOSWindowUtilsViewController?
  private var proxyChannel: FlutterMethodChannel?
  private var liveTextChannel: FlutterMethodChannel?
  private var keepAwakeActivity: NSObjectProtocol?

  private var privacyBlurEnabled = false
  private var authOnResumeEnabled = false
  private var privacyBlurView: NSVisualEffectView?
  private var lifecycleObservers: [NSObjectProtocol] = []

  private var deepLinkContinuation: AsyncStream<String>.Continuation?
  private var pendingDeepLinkURLs: [String] = []

  var shouldShowPrivacyBlur: Bool {
    isNativeUIMode && (privacyBlurEnabled || authOnResumeEnabled)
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

  func switchToFlutterUI() {
    guard isNativeUIMode else { return }
    isNativeUIMode = false
    setKeepAwake(false)
    hidePrivacyBlur()

    Task { [transport] in
      _ = try? await transport?.invoke(
        method: "app.setNativeMode",
        arguments: ["enabled": false]
      )
    }

    if let window {
      showFlutterUI(in: window)
    }
  }

  func switchToNativeUI() {
    guard Self.supportsNativeUI, !isNativeUIMode else { return }
    isNativeUIMode = true

    Task { [transport] in
      _ = try? await transport?.invoke(
        method: "app.setNativeMode",
        arguments: ["enabled": true]
      )
    }

    if let window, #available(macOS 26.0, *) {
      showNativeSwiftUI(in: window)
    }
  }

  func shutDown() {
    guard isEngineStarted, !isShutDown else { return }
    isShutDown = true
    setKeepAwake(false)
    hidePrivacyBlur()
    for observer in lifecycleObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    lifecycleObservers.removeAll()
    engine.viewController = nil
    flutterViewController = nil
    windowUtilsViewController = nil
    engine.shutDownEngine()
  }

  // MARK: - Content ViewController Swapping

  @available(macOS 26.0, *)
  private func showNativeSwiftUI(in window: NSWindow) {
    let windowFrame = window.frame

    // Detach FlutterViewController while keeping the headless engine alive.
    if engine.viewController != nil {
      engine.viewController = nil
    }
    flutterViewController = nil
    windowUtilsViewController = nil

    window.styleMask.insert(.fullSizeContentView)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.toolbarStyle = .unified
    // The SwiftUI detail column can be transparent; give it a system-colored
    // backing so it never reveals the desktop through the content area.
    window.isOpaque = true
    window.backgroundColor = .windowBackgroundColor

    let rootView = JHenTaiNativeEntryView(
      transport: transport,
      readerHooks: makeReaderHooks(),
      onRequestSwitchToFlutter: { [weak self] in
        self?.switchToFlutterUI()
      }
    )
    let hostingVC = NSHostingController(rootView: rootView)
    window.contentViewController = hostingVC
    window.setFrame(windowFrame, display: true)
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
        reason: "Reading gallery in JHenTai"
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

    window.titleVisibility = .visible
    window.titlebarAppearsTransparent = false
    window.isOpaque = false
    window.backgroundColor = .clear

    let fvc = flutterViewController ?? FlutterViewController(
      engine: engine,
      nibName: nil,
      bundle: nil
    )
    let utilsVC = windowUtilsViewController ?? MacOSWindowUtilsViewController(
      flutterViewController: fvc
    )
    flutterViewController = fvc
    windowUtilsViewController = utilsVC

    window.contentViewController = utilsVC
    window.setFrame(windowFrame, display: true)

    MainFlutterWindowManipulator.start(mainFlutterWindow: window)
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

  private func handleBridgeEvent(type: String, payload: [String: Any]) {
    switch type {
    case "engine.ready":
      if let lockEnabled = payload["lockEnabled"] as? Bool, lockEnabled {
        authOnResumeEnabled = true
      }
      refreshSecurityFlags()
      if let appleVisualStyle = payload["appleVisualStyle"] as? Bool {
        if !appleVisualStyle && isNativeUIMode {
          switchToFlutterUI()
        } else if appleVisualStyle && !isNativeUIMode && Self.supportsNativeUI {
          switchToNativeUI()
        }
      }
    case "settings.changed":
      let section = payload["section"] as? String
      let key = payload["key"] as? String
      if section == "style", key == "appleVisualStyle",
         let enabled = payload["value"] as? Bool {
        if !enabled && isNativeUIMode {
          switchToFlutterUI()
        } else if enabled && !isNativeUIMode && Self.supportsNativeUI {
          switchToNativeUI()
        }
      } else if section == "security" {
        if key == "enableBlur", let enabled = payload["value"] as? Bool {
          privacyBlurEnabled = enabled
        } else if key == "enableAuthOnResume", let enabled = payload["value"] as? Bool {
          authOnResumeEnabled = enabled
        }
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
