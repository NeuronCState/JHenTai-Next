import AVFoundation
import CFNetwork
import CoreGraphics
import Flutter
import ImageIO
import JHenTaiNativeUI
import MediaPlayer
import Speech
import SwiftUI
import UIKit

/// Owns the single shared `FlutterEngine` (headless Dart backend) on iOS and
/// dynamically hosts either:
/// - Pure native SwiftUI (`JHenTaiNativeEntryView`) on iOS 26+ when
///   `appleVisualStyle == true`
/// - `FlutterViewController(engine:)` on `< iOS 26` or when `appleVisualStyle == false`
@MainActor
final class NativeHostManager {
  static let shared = NativeHostManager()

  let engine: FlutterEngine
  private(set) var transport: FlutterBridgeTransport!

  private var isEngineStarted = false
  private(set) var isNativeUIMode = false

  private weak var window: UIWindow?
  private var toastWindow: PassthroughToastWindow?
  private var flutterViewController: FlutterViewController?
  private var proxyChannel: FlutterMethodChannel?
  private var liveTextChannel: FlutterMethodChannel?
  private var imageDecoderChannel: FlutterMethodChannel?
  private var audioDecoderChannel: FlutterMethodChannel?
  private var volumeObservation: NSKeyValueObservation?
  private var hiddenVolumeView: MPVolumeView?
  private var volumePagingHandler: (@MainActor @Sendable (Int) -> Void)?
  private var lastObservedVolume: Float = 0.5
  private var ignoreNextVolumeEvent = false

  private var privacyBlurEnabled = false
  private var authOnResumeEnabled = false
  private var privacyBlurView: UIVisualEffectView?

  private var deepLinkContinuation: AsyncStream<String>.Continuation?
  private var pendingDeepLinkURLs: [String] = []
  private var flutterDeepLinkChannel: FlutterMethodChannel?
  private var pendingFlutterDeepLinks: [String] = []

  var shouldShowPrivacyBlur: Bool {
    isNativeUIMode && (privacyBlurEnabled || authOnResumeEnabled)
  }

  /// OS 26 gate: major >= 26, same threshold as StyleSetting.isAppleOS26Plus.
  static var supportsNativeUI: Bool {
    guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 else {
      return false
    }
    if #available(iOS 26.0, *) {
      return true
    }
    return false
  }

  private static let useNativeUIDefaultsKey = "jhentai.ios.useNativeAppleUI"
  private static var persistedUseNativeUI: Bool {
    get {
      if UserDefaults.standard.object(forKey: useNativeUIDefaultsKey) == nil {
        return true
      }
      return UserDefaults.standard.bool(forKey: useNativeUIDefaultsKey)
    }
    set {
      UserDefaults.standard.set(newValue, forKey: useNativeUIDefaultsKey)
    }
  }

  private init() {
    self.engine = FlutterEngine(
      name: "jhentai_backend",
      project: nil,
      allowHeadlessExecution: true
    )
  }

  func startIfNeeded() {
    guard !isEngineStarted else { return }
    isEngineStarted = true

    let launchNative = Self.supportsNativeUI && Self.persistedUseNativeUI
    isNativeUIMode = launchNative

    // FlutterEngine on iOS requires `run(...)` before any channel message
    // handler is attached to `engine.binaryMessenger`.
    if launchNative {
      engine.run(
        withEntrypoint: nil,
        libraryURI: nil,
        initialRoute: nil,
        entrypointArgs: [NativeBridgeChannels.nativeUILaunchArg]
      )
    } else {
      engine.run()
    }

    let bridgeTransport = FlutterBridgeTransport(binaryMessenger: engine.binaryMessenger)
    bridgeTransport.setHostEventHandler { [weak self] type, payload in
      self?.handleBridgeEvent(type: type, payload: payload)
    }
    self.transport = bridgeTransport

    registerPluginsOnce()
    registerFlutterDeepLinkChannel()
  }

  func attach(window: UIWindow) {
    self.window = window
    startIfNeeded()

    if isNativeUIMode, #available(iOS 26.0, *) {
      showNativeSwiftUI(in: window, animated: false)
    } else {
      showFlutterUI(in: window, animated: false)
    }
  }

  func switchToFlutterUI() {
    Self.persistedUseNativeUI = false
    guard isNativeUIMode else { return }
    isNativeUIMode = false
    configureVolumeKeyPaging(enabled: false, handler: nil)
    UIApplication.shared.isIdleTimerDisabled = false
    hidePrivacyBlur()
    detachToastWindow()

    DispatchQueue.main.async { [weak self] in
      guard let self, !self.isNativeUIMode else { return }
      if let window = self.window {
        self.showFlutterUI(in: window, animated: false)
      }
      Task { [transport = self.transport] in
        do {
          _ = try await transport?.invoke(
            method: "app.setNativeMode",
            arguments: ["enabled": false]
          )
        } catch {
          NSLog("Failed to switch iOS engine to Flutter mode: %@", String(describing: error))
        }
      }
    }
  }

  func switchToNativeUI() {
    Self.persistedUseNativeUI = true
    guard Self.supportsNativeUI, !isNativeUIMode else { return }
    isNativeUIMode = true

    DispatchQueue.main.async { [weak self] in
      guard let self, self.isNativeUIMode else { return }
      Task { [transport = self.transport] in
        do {
          _ = try await transport?.invoke(
            method: "app.setNativeMode",
            arguments: ["enabled": true]
          )
        } catch {
          NSLog("Failed to switch iOS engine to Native mode: %@", String(describing: error))
        }
      }

      if let window = self.window, #available(iOS 26.0, *) {
        self.showNativeSwiftUI(in: window, animated: true)
      }
    }
  }

  // MARK: - Root ViewController Swapping

  @available(iOS 26.0, *)
  private func showNativeSwiftUI(in window: UIWindow, animated: Bool) {
    AppleNativeShell.shared.hideTabShell()
    window.overrideUserInterfaceStyle = .unspecified
    // Detach FlutterViewController while keeping the headless engine alive.
    if engine.viewController != nil {
      engine.viewController = nil
    }
    flutterViewController = nil

    let rootView = JHenTaiNativeEntryView(
      transport: transport,
      readerHooks: makeReaderHooks(),
      onRequestSwitchToFlutter: { [weak self] in
        self?.switchToFlutterUI()
      },
      onClientReady: { [weak self, weak window] client in
        guard let self, let window else { return }
        self.attachToastWindow(client: client, to: window)
      }
    )
    let hostingVC = UIHostingController(rootView: rootView)
    setRootViewController(hostingVC, in: window, animated: animated)
  }

  @available(iOS 26.0, *)
  private func attachToastWindow(client: JHenTaiBridgeClient, to hostWindow: UIWindow) {
    detachToastWindow()
    guard let scene = hostWindow.windowScene else { return }
    let overlay = PassthroughToastWindow(windowScene: scene)
    overlay.windowLevel = .statusBar + 1
    overlay.backgroundColor = .clear
    overlay.isOpaque = false
    overlay.hasActiveOverlay = { [weak client] in
      guard let client else { return false }
      return client.activeToast != nil || client.activeSnack != nil
    }
    let hosting = UIHostingController(rootView: ToastSnackOverlayView(client: client))
    hosting.view.backgroundColor = .clear
    hosting.view.isOpaque = false
    overlay.rootViewController = hosting
    overlay.isHidden = false
    toastWindow = overlay
  }

  private func detachToastWindow() {
    toastWindow?.isHidden = true
    toastWindow?.rootViewController = nil
    toastWindow = nil
  }

  // MARK: - Reader Platform Hooks

  private func makeReaderHooks() -> NativeReaderHostHooks {
    NativeReaderHostHooks(
      setKeepAwake: { enabled in
        UIApplication.shared.isIdleTimerDisabled = enabled
      },
      setVolumeKeyPagingEnabled: { [weak self] enabled, handler in
        self?.configureVolumeKeyPaging(enabled: enabled, handler: handler)
      },
      toggleFullScreen: nil,
      invokeLiveTextOCR: { filePath in
        try await Self.runLiveTextOCR(filePath: filePath)
      }
    )
  }

  private func configureVolumeKeyPaging(
    enabled: Bool,
    handler: (@MainActor @Sendable (Int) -> Void)?
  ) {
    volumeObservation?.invalidate()
    volumeObservation = nil
    hiddenVolumeView?.removeFromSuperview()
    hiddenVolumeView = nil
    volumePagingHandler = nil
    ignoreNextVolumeEvent = false

    guard enabled, let handler else { return }
    volumePagingHandler = handler

    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.ambient, options: .mixWithOthers)
    try? session.setActive(true)
    lastObservedVolume = session.outputVolume

    if let window {
      let volumeView = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
      volumeView.alpha = 0.01
      volumeView.isUserInteractionEnabled = false
      window.addSubview(volumeView)
      hiddenVolumeView = volumeView
    }

    volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
      guard let newVolume = change.newValue else { return }
      Task { @MainActor [weak self] in
        self?.handleVolumeChange(newVolume)
      }
    }
  }

  private func handleVolumeChange(_ newVolume: Float) {
    if ignoreNextVolumeEvent {
      ignoreNextVolumeEvent = false
      lastObservedVolume = newVolume
      return
    }
    let delta: Int
    if newVolume < lastObservedVolume {
      delta = 1
    } else if newVolume > lastObservedVolume {
      delta = -1
    } else {
      return
    }

    let clampedTarget = min(max(lastObservedVolume, 0.1), 0.9)
    volumePagingHandler?(delta)

    if let slider = hiddenVolumeView?.subviews.compactMap({ $0 as? UISlider }).first {
      ignoreNextVolumeEvent = true
      slider.value = clampedTarget
    } else {
      lastObservedVolume = newVolume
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

  private func showFlutterUI(in window: UIWindow, animated: Bool) {
    transport?.clearPendingLocalEvents()
    pendingDeepLinkURLs.removeAll()
    let fvc = flutterViewController ?? FlutterViewController(
      engine: engine,
      nibName: nil,
      bundle: nil
    )
    fvc.view.backgroundColor = .systemBackground
    flutterViewController = fvc
    setRootViewController(fvc, in: window, animated: false)
    window.makeKeyAndVisible()
    fvc.view.setNeedsLayout()
    fvc.view.layoutIfNeeded()
  }

  private func setRootViewController(
    _ viewController: UIViewController,
    in window: UIWindow,
    animated: Bool
  ) {
    guard window.rootViewController !== viewController else { return }
    if animated {
      UIView.transition(
        with: window,
        duration: 0.25,
        options: [.transitionCrossDissolve, .allowAnimatedContent],
        animations: {
          window.rootViewController = viewController
        }
      )
    } else {
      window.rootViewController = viewController
    }
  }

  // MARK: - Privacy Blur & Deep Links

  func showPrivacyBlur(in targetWindow: UIWindow? = nil) {
    guard shouldShowPrivacyBlur, let hostWindow = targetWindow ?? window else { return }
    guard privacyBlurView == nil else { return }

    let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    blurView.frame = hostWindow.bounds
    blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    blurView.tag = 0x4A48_424C
    hostWindow.addSubview(blurView)
    privacyBlurView = blurView
  }

  func hidePrivacyBlur() {
    guard let blurView = privacyBlurView else { return }
    privacyBlurView = nil
    UIView.animate(
      withDuration: 0.18,
      animations: { blurView.alpha = 0 },
      completion: { _ in blurView.removeFromSuperview() }
    )
  }

  func handleIncomingURL(_ url: URL) {
    guard isNativeUIMode else {
      forwardDeepLinkToFlutter(url)
      return
    }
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

  /// In Flutter UI mode there is no SwiftUI event subscriber. Forward URLs to
  /// the Dart-side Flutter deep-link handler instead of buffering them for a
  /// future SwiftUI view (which would replay them as stale links).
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

  /// Dart pulls URLs queued before its handler was installed (for example an
  /// iOS cold-start URL) after it has registered the Flutter deep-link handler.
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

  func makeDeepLinkStream() -> AsyncStream<String> {
    AsyncStream<String> { continuation in
      self.deepLinkContinuation = continuation
      let buffered = self.pendingDeepLinkURLs
      self.pendingDeepLinkURLs.removeAll()
      for url in buffered {
        continuation.yield(url)
      }
      continuation.onTermination = { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.deepLinkContinuation = nil
        }
      }
    }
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
        Self.persistedUseNativeUI = useNative
        if !useNative && isNativeUIMode {
          switchToFlutterUI()
        } else if useNative && !isNativeUIMode && Self.supportsNativeUI {
          switchToNativeUI()
        }
      }
    case "settings.changed":
      let section = payload["section"] as? String
      let key = payload["key"] as? String
      if section == "style",
         key == "appleVisualStyle" || key == "preferNativeAppleUI",
         let useNative = Self.resolveUseNativeUI(from: payload) {
        Self.persistedUseNativeUI = useNative
        if !useNative && isNativeUIMode {
          switchToFlutterUI()
        } else if useNative && !isNativeUIMode && Self.supportsNativeUI {
          switchToNativeUI()
        }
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
    default:
      break
    }
  }

  // MARK: - Plugin Registration

  private func registerPluginsOnce() {
    GeneratedPluginRegistrant.register(with: engine)

    // Also register AppleNativeShell so iOS 26+ can run Apple Flutter mode.
    AppleNativeShell.register(with: engine)

    registerSystemProxyChannel()
    registerLiveTextChannel()
    registerImageDecoderChannel()
    registerAudioDecoderChannel()
  }

  private func registerSystemProxyChannel() {
    guard let registrar = engine.registrar(forPlugin: "SystemProxyReader") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "jhentai/system_proxy",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "read" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard var settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue()
        as? [String: Any] else {
        result(FlutterError(code: "PROXY_SETTINGS_UNAVAILABLE", message: nil, details: nil))
        return
      }
      // The iOS Wi-Fi HTTP proxy applies to HTTPS destinations via CONNECT.
      if settings["HTTPSEnable"] == nil, let enabled = settings["HTTPEnable"] {
        settings["HTTPSEnable"] = enabled
        settings["HTTPSProxy"] = settings["HTTPProxy"]
        settings["HTTPSPort"] = settings["HTTPPort"]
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
    guard let registrar = engine.registrar(forPlugin: "LiveTextOcr") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: LiveTextOCR.channelName,
      binaryMessenger: registrar.messenger()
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
    guard let registrar = engine.registrar(forPlugin: "NativeImageDecoder") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "jhentai/native_image_decoder",
      binaryMessenger: registrar.messenger()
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
    guard let registrar = engine.registrar(forPlugin: "NativeAudioDecoder") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "jhentai/native_audio_decoder",
      binaryMessenger: registrar.messenger()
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

/// Transparent overlay window hosted above all presented sheets for top-sliding
/// toasts and snack banners. Touches outside the active top banner pass straight through.
private final class PassthroughToastWindow: UIWindow {
  var hasActiveOverlay: (() -> Bool)?

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard hasActiveOverlay?() == true else { return nil }
    // Restrict interception to the top notification region so sheets and controls
    // below stay interactive even while a toast/snack is displayed.
    guard point.y <= safeAreaInsets.top + 240 else { return nil }
    guard let hit = super.hitTest(point, with: event) else { return nil }
    if hit === self || hit === rootViewController?.view {
      return nil
    }
    return hit
  }
}
