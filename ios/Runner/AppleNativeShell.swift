import Flutter
import UIKit

/// Hosts the native UIKit shell (`UITabBarController`) and registers native
/// UIKit control factories (`UISwitch`, `UISlider`, `UIMenu`) when the Apple
/// visual style is enabled on iOS.
final class AppleNativeShell: NSObject {
  static let shellChannelName = "jhentai/apple_native_shell"
  static let switchViewType = "jhentai/apple_native_switch"
  static let sliderViewType = "jhentai/apple_native_slider"
  static let menuButtonViewType = "jhentai/apple_native_menu_button"

  private static var sharedInstance: AppleNativeShell?

  private let channel: FlutterMethodChannel
  private weak var tabController: AppleNativeTabBarController?
  private var pendingSyncArgs: [String: Any]?
  private var pendingRetryWorkItem: DispatchWorkItem?
  private var retryCount = 0

  static func register(with registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "AppleNativeShell") else {
      return
    }
    let messenger = registrar.messenger()
    let channel = FlutterMethodChannel(
      name: shellChannelName,
      binaryMessenger: messenger
    )
    let shell = AppleNativeShell(channel: channel)
    sharedInstance = shell

    channel.setMethodCallHandler { [weak shell] call, result in
      shell?.handleMethodCall(call, result: result)
    }

    registrar.register(
      AppleNativeSwitchFactory(messenger: messenger),
      withId: switchViewType
    )
    registrar.register(
      AppleNativeSliderFactory(messenger: messenger),
      withId: sliderViewType
    )
    registrar.register(
      AppleNativeMenuButtonFactory(messenger: messenger),
      withId: menuButtonViewType
    )
  }

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  private func handleMethodCall(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    switch call.method {
    case "syncTabShell":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: nil, details: nil))
        return
      }
      DispatchQueue.main.async {
        self.applyTabShellSync(args)
        result(nil)
      }
    case "showAlert":
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "INVALID_ARGS", message: nil, details: nil))
        return
      }
      DispatchQueue.main.async {
        self.presentNativeAlert(args: args, result: result)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func activeWindow() -> UIWindow? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
    let foregroundScene =
      scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    return foregroundScene?.windows.first { $0.isKeyWindow }
      ?? foregroundScene?.windows.first
  }

  private func locateFlutterViewController(in window: UIWindow) -> FlutterViewController? {
    if let existing = tabController?.flutterViewController {
      return existing
    }
    if let fvc = window.rootViewController as? FlutterViewController {
      return fvc
    }
    return window.rootViewController?.children
      .compactMap { $0 as? FlutterViewController }
      .first
  }

  private func topViewController(from root: UIViewController?) -> UIViewController? {
    var current = root
    while let presented = current?.presentedViewController {
      current = presented
    }
    return current
  }

  private func applyTabShellSync(_ args: [String: Any]) {
    pendingSyncArgs = args

    guard let window = activeWindow(),
      let fvc = locateFlutterViewController(in: window)
    else {
      scheduleRetrySync()
      return
    }
    retryCount = 0
    pendingRetryWorkItem?.cancel()
    pendingRetryWorkItem = nil

    let enabled = args["enabled"] as? Bool ?? false
    let visible = args["visible"] as? Bool ?? false
    let selectedIndex = args["selectedIndex"] as? Int ?? 0
    let tabs = args["tabs"] as? [[String: Any]] ?? []
    let themeMode = args["themeMode"] as? String ?? "system"

    if !enabled && tabController == nil {
      // Material mode before Apple mode was ever enabled: leave the
      // FlutterViewController untouched at the window root.
      return
    }

    let controller: AppleNativeTabBarController
    if let existing = tabController {
      controller = existing
    } else {
      let created = AppleNativeTabBarController(
        flutterViewController: fvc,
        channel: channel
      )
      window.rootViewController = created
      window.makeKeyAndVisible()
      created.attachFlutterToSelectedHost()
      tabController = created
      controller = created
    }

    controller.applyState(
      visible: enabled && visible,
      selectedIndex: selectedIndex,
      tabs: tabs,
      themeMode: themeMode
    )
  }

  private func scheduleRetrySync() {
    guard retryCount < 20 else { return }
    retryCount += 1
    pendingRetryWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self = self, let args = self.pendingSyncArgs else { return }
      self.applyTabShellSync(args)
    }
    pendingRetryWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: item)
  }

  private func presentNativeAlert(
    args: [String: Any],
    result: @escaping FlutterResult
  ) {
    guard let window = activeWindow(),
      let presenter = topViewController(from: window.rootViewController)
    else {
      result(nil)
      return
    }

    let title = args["title"] as? String
    let message = args["message"] as? String
    let cancelTitle = args["cancelTitle"] as? String
    let confirmTitle = args["confirmTitle"] as? String ?? "OK"
    let themeMode = args["themeMode"] as? String ?? "system"

    let alert = UIAlertController(
      title: title,
      message: message,
      preferredStyle: .alert
    )
    alert.overrideUserInterfaceStyle = Self.interfaceStyle(for: themeMode)

    if let cancelTitle = cancelTitle, !cancelTitle.isEmpty {
      alert.addAction(
        UIAlertAction(title: cancelTitle, style: .cancel) { _ in
          result(false)
        }
      )
    }
    alert.addAction(
      UIAlertAction(title: confirmTitle, style: .default) { _ in
        result(true)
      }
    )
    presenter.present(alert, animated: true)
  }

  static func interfaceStyle(for themeMode: String) -> UIUserInterfaceStyle {
    switch themeMode {
    case "light":
      return .light
    case "dark":
      return .dark
    default:
      return .unspecified
    }
  }
}

private final class AppleTabHostViewController: UIViewController {
  let tabIndex: Int

  init(tabIndex: Int) {
    self.tabIndex = tabIndex
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
  }
}

/// Top-level UIKit UITabBarController that keeps the single FlutterViewController
/// mounted inside whichever tab host is active, letting iOS 26 render genuine
/// Liquid Glass and adaptively position the tab bar across iPhone, iPad, and
/// iPhone Duo layouts.
private final class AppleNativeTabBarController: UITabBarController,
  UITabBarControllerDelegate
{
  let flutterViewController: FlutterViewController
  private let channel: FlutterMethodChannel
  private var hosts: [AppleTabHostViewController] = []
  private var lastTabSignature: String = ""
  private var isSyncingFromDart = false
  private var shouldSelectWasAlreadyCurrent = false

  init(flutterViewController: FlutterViewController, channel: FlutterMethodChannel) {
    self.flutterViewController = flutterViewController
    self.channel = channel
    super.init(nibName: nil, bundle: nil)
    delegate = self

    let appearance = UITabBarAppearance()
    appearance.configureWithDefaultBackground()
    tabBar.standardAppearance = appearance
    tabBar.scrollEdgeAppearance = appearance
    tabBar.isTranslucent = true

    hosts = (0..<3).map { index in
      let vc = AppleTabHostViewController(tabIndex: index)
      vc.tabBarItem = Self.defaultTabBarItem(for: index)
      return vc
    }
    viewControllers = hosts
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var childForStatusBarStyle: UIViewController? {
    flutterViewController
  }

  override var childForStatusBarHidden: UIViewController? {
    flutterViewController
  }

  override var childForHomeIndicatorAutoHidden: UIViewController? {
    flutterViewController
  }

  func attachFlutterToSelectedHost() {
    let idx = max(0, min(selectedIndex, hosts.count - 1))
    attachFlutter(to: hosts[idx])
  }

  func applyState(
    visible: Bool,
    selectedIndex: Int,
    tabs: [[String: Any]],
    themeMode: String
  ) {
    overrideUserInterfaceStyle = AppleNativeShell.interfaceStyle(for: themeMode)
    updateTabItems(tabs)

    let clamped = max(0, min(selectedIndex, hosts.count - 1))
    if self.selectedIndex != clamped {
      isSyncingFromDart = true
      self.selectedIndex = clamped
      attachFlutter(to: hosts[clamped])
      isSyncingFromDart = false
    } else {
      attachFlutter(to: hosts[clamped])
    }

    if #available(iOS 18.0, *) {
      if isTabBarHidden != !visible {
        setTabBarHidden(!visible, animated: false)
      }
    }
    tabBar.isHidden = !visible
    tabBar.isUserInteractionEnabled = visible
  }

  private func updateTabItems(_ tabs: [[String: Any]]) {
    guard tabs.count == hosts.count else { return }
    let signature = tabs.map {
      let t = $0["title"] as? String ?? ""
      let s = $0["symbol"] as? String ?? ""
      let ss = $0["selectedSymbol"] as? String ?? ""
      return "\(t)|\(s)|\(ss)"
    }.joined(separator: ";")
    guard signature != lastTabSignature else { return }
    lastTabSignature = signature

    for (index, itemArgs) in tabs.enumerated() {
      let title = itemArgs["title"] as? String
      let symbol = itemArgs["symbol"] as? String ?? "circle"
      let selectedSymbol = itemArgs["selectedSymbol"] as? String ?? symbol
      let item = UITabBarItem(
        title: title,
        image: UIImage(systemName: symbol),
        selectedImage: UIImage(systemName: selectedSymbol)
      )
      item.tag = index
      hosts[index].tabBarItem = item
    }
  }

  private func attachFlutter(to host: AppleTabHostViewController) {
    guard flutterViewController.parent !== host else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if flutterViewController.parent != nil {
      flutterViewController.willMove(toParent: nil)
      flutterViewController.view.removeFromSuperview()
      flutterViewController.removeFromParent()
    }
    host.addChild(flutterViewController)
    flutterViewController.view.frame = host.view.bounds
    flutterViewController.view.autoresizingMask = [
      .flexibleWidth, .flexibleHeight,
    ]
    host.view.addSubview(flutterViewController.view)
    flutterViewController.didMove(toParent: host)
    CATransaction.commit()
  }

  func tabBarController(
    _ tabBarController: UITabBarController,
    shouldSelect viewController: UIViewController
  ) -> Bool {
    shouldSelectWasAlreadyCurrent =
      (tabBarController.selectedViewController === viewController)
    if shouldSelectWasAlreadyCurrent,
      let host = viewController as? AppleTabHostViewController,
      !isSyncingFromDart
    {
      channel.invokeMethod("onTabSelected", arguments: host.tabIndex)
    }
    return true
  }

  func tabBarController(
    _ tabBarController: UITabBarController,
    didSelect viewController: UIViewController
  ) {
    guard let host = viewController as? AppleTabHostViewController else {
      return
    }
    attachFlutter(to: host)
    if !isSyncingFromDart && !shouldSelectWasAlreadyCurrent {
      channel.invokeMethod("onTabSelected", arguments: host.tabIndex)
    }
    shouldSelectWasAlreadyCurrent = false
  }

  private static func defaultTabBarItem(for index: Int) -> UITabBarItem {
    switch index {
    case 0:
      return UITabBarItem(
        title: "Home",
        image: UIImage(systemName: "house"),
        selectedImage: UIImage(systemName: "house.fill")
      )
    case 1:
      return UITabBarItem(
        title: "Download",
        image: UIImage(systemName: "arrow.down.circle"),
        selectedImage: UIImage(systemName: "arrow.down.circle.fill")
      )
    default:
      return UITabBarItem(
        title: "Settings",
        image: UIImage(systemName: "gearshape"),
        selectedImage: UIImage(systemName: "gearshape.fill")
      )
    }
  }
}

// MARK: - Native UISwitch PlatformView

final class AppleNativeSwitchFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    AppleNativeSwitchView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

private final class AppleNativeSwitchView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let uiSwitch: UISwitch
  private let channel: FlutterMethodChannel

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    container = UIView(frame: frame)
    container.backgroundColor = .clear
    uiSwitch = UISwitch()
    uiSwitch.translatesAutoresizingMaskIntoConstraints = false
    channel = FlutterMethodChannel(
      name: "\(AppleNativeShell.switchViewType)_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    container.addSubview(uiSwitch)
    NSLayoutConstraint.activate([
      uiSwitch.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      uiSwitch.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])

    apply(args: args, animated: false)
    uiSwitch.addTarget(
      self,
      action: #selector(handleValueChanged),
      for: .valueChanged
    )
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update", let dict = call.arguments as? [String: Any] {
        self?.apply(args: dict, animated: dict["animated"] as? Bool ?? true)
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    container
  }

  private func apply(args: [String: Any]?, animated: Bool) {
    guard let args = args else { return }
    let value = args["value"] as? Bool ?? false
    let enabled = args["enabled"] as? Bool ?? true
    let interactive = args["interactive"] as? Bool ?? true
    let themeMode = args["themeMode"] as? String ?? "system"

    uiSwitch.isEnabled = enabled
    uiSwitch.isUserInteractionEnabled = enabled && interactive
    container.isUserInteractionEnabled = enabled && interactive
    container.overrideUserInterfaceStyle = AppleNativeShell.interfaceStyle(
      for: themeMode
    )
    if uiSwitch.isOn != value {
      uiSwitch.setOn(value, animated: animated)
    }
  }

  @objc private func handleValueChanged() {
    channel.invokeMethod("onChanged", arguments: uiSwitch.isOn)
  }
}

// MARK: - Native UISlider PlatformView

final class AppleNativeSliderFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    AppleNativeSliderView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

private final class AppleNativeSliderView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let slider: UISlider
  private let channel: FlutterMethodChannel
  private var divisions: Int?

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    container = UIView(frame: frame)
    container.backgroundColor = .clear
    slider = UISlider()
    slider.translatesAutoresizingMaskIntoConstraints = false
    channel = FlutterMethodChannel(
      name: "\(AppleNativeShell.sliderViewType)_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    container.addSubview(slider)
    NSLayoutConstraint.activate([
      slider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      slider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      slider.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])

    apply(args: args)
    slider.addTarget(
      self,
      action: #selector(handleValueChanged),
      for: .valueChanged
    )
    slider.addTarget(
      self,
      action: #selector(handleChangeEnd),
      for: [.touchUpInside, .touchUpOutside, .touchCancel]
    )
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update", let dict = call.arguments as? [String: Any] {
        self?.apply(args: dict)
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    container
  }

  private func apply(args: [String: Any]?) {
    guard let args = args else { return }
    let minVal = Float(args["min"] as? Double ?? 0.0)
    let maxVal = Float(args["max"] as? Double ?? 1.0)
    let val = Float(args["value"] as? Double ?? 0.0)
    let themeMode = args["themeMode"] as? String ?? "system"
    divisions = args["divisions"] as? Int

    slider.minimumValue = minVal
    slider.maximumValue = max(maxVal, minVal)
    container.overrideUserInterfaceStyle = AppleNativeShell.interfaceStyle(
      for: themeMode
    )
    if !slider.isTracking {
      slider.setValue(val, animated: false)
    }
  }

  private func snappedValue() -> Double {
    let raw = Double(slider.value)
    guard let divisions = divisions, divisions > 0 else {
      return raw
    }
    let minVal = Double(slider.minimumValue)
    let maxVal = Double(slider.maximumValue)
    let span = maxVal - minVal
    guard span > 0 else { return raw }
    let step = span / Double(divisions)
    let snapped = minVal + (round((raw - minVal) / step) * step)
    let clamped = min(max(snapped, minVal), maxVal)
    if abs(Double(slider.value) - clamped) > 0.0001 {
      slider.setValue(Float(clamped), animated: false)
    }
    return clamped
  }

  @objc private func handleValueChanged() {
    channel.invokeMethod("onChanged", arguments: snappedValue())
  }

  @objc private func handleChangeEnd() {
    channel.invokeMethod("onChangeEnd", arguments: snappedValue())
  }
}

// MARK: - Native UIMenu Button PlatformView

final class AppleNativeMenuButtonFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    AppleNativeMenuButtonView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

private final class AppleNativeMenuButtonView: NSObject, FlutterPlatformView {
  private let button: UIButton
  private let channel: FlutterMethodChannel

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    button = UIButton(type: .system)
    button.frame = frame
    button.backgroundColor = .clear
    button.showsMenuAsPrimaryAction = true
    channel = FlutterMethodChannel(
      name: "\(AppleNativeShell.menuButtonViewType)_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    apply(args: args)
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update", let dict = call.arguments as? [String: Any] {
        self?.apply(args: dict)
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  func view() -> UIView {
    button
  }

  private func apply(args: [String: Any]?) {
    guard let args = args else { return }
    let items = args["items"] as? [[String: Any]] ?? []
    let enabled = args["enabled"] as? Bool ?? true
    let themeMode = args["themeMode"] as? String ?? "system"

    button.isEnabled = enabled && !items.isEmpty
    button.overrideUserInterfaceStyle = AppleNativeShell.interfaceStyle(
      for: themeMode
    )

    let actions: [UIAction] = items.enumerated().map { index, item in
      let title = item["title"] as? String ?? ""
      let subtitle = item["subtitle"] as? String
      let itemEnabled = item["enabled"] as? Bool ?? true
      let isDestructive = item["isDestructive"] as? Bool ?? false
      let isSelected = item["isSelected"] as? Bool ?? false
      let symbol = item["symbol"] as? String

      var attributes: UIMenuElement.Attributes = []
      if !itemEnabled {
        attributes.insert(.disabled)
      }
      if isDestructive {
        attributes.insert(.destructive)
      }

      let action = UIAction(
        title: title,
        subtitle: subtitle,
        image: symbol.flatMap { UIImage(systemName: $0) },
        attributes: attributes,
        state: isSelected ? .on : .off
      ) { [weak self] _ in
        self?.channel.invokeMethod("onSelected", arguments: index)
      }
      return action
    }

    button.menu = UIMenu(title: "", children: actions)
  }
}
