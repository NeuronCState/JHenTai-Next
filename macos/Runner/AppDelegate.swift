import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    if let url = urls.first, NativeHostManager.shared.isNativeUIMode {
      NativeHostManager.shared.handleIncomingURL(url)
      return
    }
    super.application(application, open: urls)
  }

  override func applicationWillTerminate(_ notification: Notification) {
    NativeHostManager.shared.shutDown()
    super.applicationWillTerminate(notification)
  }
}
