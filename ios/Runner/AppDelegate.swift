import Flutter
import CFNetwork
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var liveTextChannel: FlutterMethodChannel?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    AppleNativeShell.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SystemProxyReader") {
      let proxyChannel = FlutterMethodChannel(name: "jhentai/system_proxy", binaryMessenger: registrar.messenger())
      proxyChannel.setMethodCallHandler { call, result in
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
        let keys = ["HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy",
                    "HTTPSPort", "SOCKSEnable", "SOCKSProxy", "SOCKSPort", "ExceptionsList",
                    "ExcludeSimpleHostnames", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
        result(settings.filter { keys.contains($0.key) })
      }
    }
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LiveTextOcr") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: LiveTextOCR.channelName,
      binaryMessenger: registrar.messenger())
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
  }
}
