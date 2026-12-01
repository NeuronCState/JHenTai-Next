import Cocoa
import FlutterMacOS
import window_manager

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    NativeHostManager.shared.attach(window: self)
    super.awakeFromNib()
  }

  override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    if !NativeHostManager.shared.isNativeUIMode {
      hiddenWindowAtLaunch()
    }
  }
}
