import Flutter
import UIKit

/// Custom `FlutterSceneDelegate` subclass that attaches the window to
/// `NativeHostManager`'s shared `FlutterEngine` instead of creating an implicit
/// engine from `Main.storyboard`.
class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else {
      super.scene(scene, willConnectTo: session, options: connectionOptions)
      return
    }

    let hostManager = NativeHostManager.shared
    hostManager.startIfNeeded()
    registerSceneLifeCycle(with: hostManager.engine)

    let window = UIWindow(windowScene: windowScene)
    self.window = window
    hostManager.attach(window: window)
    window.makeKeyAndVisible()

    if let launchURL = connectionOptions.urlContexts.first?.url
      ?? connectionOptions.userActivities.first?.webpageURL {
      hostManager.handleIncomingURL(launchURL)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    if let url = URLContexts.first?.url {
      NativeHostManager.shared.handleIncomingURL(url)
      if NativeHostManager.shared.isNativeUIMode {
        return
      }
    }
    super.scene(scene, openURLContexts: URLContexts)
  }

  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if let url = userActivity.webpageURL {
      NativeHostManager.shared.handleIncomingURL(url)
      if NativeHostManager.shared.isNativeUIMode {
        return
      }
    }
    super.scene(scene, continue: userActivity)
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    super.sceneWillResignActive(scene)
    NativeHostManager.shared.showPrivacyBlur(in: window)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    NativeHostManager.shared.hidePrivacyBlur()
  }
}
