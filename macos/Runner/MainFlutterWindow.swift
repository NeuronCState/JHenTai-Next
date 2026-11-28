import Cocoa
import CFNetwork
import FlutterMacOS
import macos_window_utils
import window_manager

class MainFlutterWindow: NSWindow {
  private var liveTextChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    titleVisibility = .visible
    titlebarAppearsTransparent = false
    isOpaque = false
    backgroundColor = .clear

    let windowFrame = self.frame
    let macOSWindowUtilsViewController = MacOSWindowUtilsViewController()
    self.contentViewController = macOSWindowUtilsViewController
    self.setFrame(windowFrame, display: true)

    /* Initialize the macos_window_utils plugin */
    MainFlutterWindowManipulator.start(mainFlutterWindow: self)

    RegisterGeneratedPlugins(registry: macOSWindowUtilsViewController.flutterViewController)

    let proxyChannel = FlutterMethodChannel(
      name: "jhentai/system_proxy",
      binaryMessenger: macOSWindowUtilsViewController.flutterViewController.engine.binaryMessenger)
    proxyChannel.setMethodCallHandler { call, result in
      guard call.method == "read" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue()
        as? [String: Any] else {
        result(FlutterError(code: "PROXY_SETTINGS_UNAVAILABLE", message: nil, details: nil))
        return
      }
      let keys = ["HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy",
                  "HTTPSPort", "SOCKSEnable", "SOCKSProxy", "SOCKSPort", "ExceptionsList",
                  "ExcludeSimpleHostnames", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
      result(settings.filter { keys.contains($0.key) })
    }

    let channel = FlutterMethodChannel(
      name: LiveTextOCR.channelName,
      binaryMessenger: macOSWindowUtilsViewController.flutterViewController.engine.binaryMessenger)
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
              result(FlutterError(code: "OCR_FAILED",
                                  message: error.localizedDescription,
                                  details: nil))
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
              result(FlutterError(code: code,
                                  message: nsError.localizedDescription,
                                  details: nil))
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    liveTextChannel = channel

    super.awakeFromNib()
  }

  override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    hiddenWindowAtLaunch()
  }
}
