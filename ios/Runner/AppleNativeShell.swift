import Flutter
import UIKit

/// Bridges Flutter's Apple visual mode to real UIKit system chrome and controls
/// on iOS:
/// - Floating UITabBar overlay (`jhentai/apple_native_shell`) that keeps the
///   host FlutterViewController attached at all times and adapts placement for
///   compact portrait vs iPhone Duo / wide layouts
/// - System `UIAlertController` alerts (`showAlert` on the shell channel)
/// - `UISwitch` PlatformView (`jhentai/apple_native_switch`)
/// - `UISlider` PlatformView (`jhentai/apple_native_slider`)
/// - `UIButton` (`UIButton.Configuration`) PlatformView (`jhentai/apple_native_button`)
/// - `UIButton` + `UIMenu` PlatformView (`jhentai/apple_native_menu_button`)
final class AppleNativeShell: NSObject {
  static let shellChannelName = "jhentai/apple_native_shell"
  static let switchViewType = "jhentai/apple_native_switch"
  static let sliderViewType = "jhentai/apple_native_slider"
  static let buttonViewType = "jhentai/apple_native_button"
  static let menuButtonViewType = "jhentai/apple_native_menu_button"

  static let shared = AppleNativeShell()

  private var channel: FlutterMethodChannel?
  private weak var tabHostView: AppleNativeTabBarHostView?
  private var lastSelectedIndex: Int = 0
  private var lastShouldShowTabBar: Bool = false

  private override init() {
    super.init()
  }

  static func register(with registry: FlutterPluginRegistry) {
    // Register the plugin key once; calling `registrar(forPlugin:)` twice with
    // the same key triggers Flutter's Duplicate plugin key assertion on iOS.
    guard let registrar = registry.registrar(forPlugin: "AppleNativeShell") else {
      return
    }
    let binaryMessenger = registrar.messenger()
    shared.attach(messenger: binaryMessenger)

    registrar.register(
      AppleNativeSwitchFactory(messenger: binaryMessenger),
      withId: switchViewType
    )
    registrar.register(
      AppleNativeSliderFactory(messenger: binaryMessenger),
      withId: sliderViewType
    )
    registrar.register(
      AppleNativeButtonFactory(messenger: binaryMessenger),
      withId: buttonViewType
    )
    registrar.register(
      AppleNativeMenuButtonFactory(messenger: binaryMessenger),
      withId: menuButtonViewType
    )
  }

  func attach(messenger: FlutterBinaryMessenger) {
    let methodChannel = FlutterMethodChannel(
      name: Self.shellChannelName,
      binaryMessenger: messenger
    )
    self.channel = methodChannel

    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "syncTabShell", "syncShell":
        self.handleSyncShell(call.arguments, result: result)
      case "showAlert":
        self.handleShowAlert(call.arguments, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func keyWindowAndFlutterController() -> (UIWindow, FlutterViewController)? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
    let orderedScenes = scenes.sorted { lhs, rhs in
      let lhsActive = lhs.activationState == .foregroundActive ? 1 : 0
      let rhsActive = rhs.activationState == .foregroundActive ? 1 : 0
      return lhsActive > rhsActive
    }
    let windows = orderedScenes.flatMap { $0.windows }.sorted { lhs, rhs in
      (lhs.isKeyWindow ? 1 : 0) > (rhs.isKeyWindow ? 1 : 0)
    }

    for window in windows {
      if let fvc = window.rootViewController as? FlutterViewController {
        return (window, fvc)
      }
      if let fvc = findFlutterViewController(from: window.rootViewController) {
        return (window, fvc)
      }
    }
    return nil
  }

  private func findFlutterViewController(from vc: UIViewController?) -> FlutterViewController? {
    guard let vc = vc else { return nil }
    if let fvc = vc as? FlutterViewController { return fvc }
    for child in vc.children {
      if let found = findFlutterViewController(from: child) {
        return found
      }
    }
    if let presented = vc.presentedViewController {
      return findFlutterViewController(from: presented)
    }
    return nil
  }

  private func ensureTabHostView(in window: UIWindow) -> AppleNativeTabBarHostView {
    if let existing = tabHostView, existing.superview === window {
      if window.subviews.last !== existing {
        window.bringSubviewToFront(existing)
      }
      return existing
    }
    tabHostView?.removeFromSuperview()
    let host = AppleNativeTabBarHostView(frame: window.bounds)
    host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.onSelectTab = { [weak self] index in
      self?.notifyTabSelected(index)
    }
    window.addSubview(host)
    window.bringSubviewToFront(host)
    tabHostView = host
    return host
  }

  private func handleSyncShell(_ args: Any?, result: @escaping FlutterResult) {
    guard let dict = args as? [String: Any] else {
      result(nil)
      return
    }

    let enabled = (dict["enabled"] as? Bool) ?? false
    let visible = (dict["visible"] as? Bool) ?? false
    let selectedIndex = (dict["selectedIndex"] as? Int) ?? lastSelectedIndex
    let themeMode = (dict["themeMode"] as? String) ?? "system"
    let rawTabs = dict["tabs"] as? [[String: Any]] ?? []

    lastSelectedIndex = selectedIndex
    let shouldShowTabBar = enabled && visible && !rawTabs.isEmpty
    lastShouldShowTabBar = shouldShowTabBar

    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(nil)
        return
      }
      guard let (window, fvc) = self.keyWindowAndFlutterController() else {
        result(nil)
        return
      }

      let style = Self.userInterfaceStyle(for: themeMode)
      window.overrideUserInterfaceStyle = style
      fvc.overrideUserInterfaceStyle = style

      if !shouldShowTabBar {
        self.tabHostView?.isHidden = true
        result(nil)
        return
      }

      let host = self.ensureTabHostView(in: window)
      host.overrideUserInterfaceStyle = style
      host.update(tabs: rawTabs, selectedIndex: selectedIndex, visible: true)
      result(nil)
    }
  }

  func notifyTabSelected(_ index: Int) {
    lastSelectedIndex = index
    channel?.invokeMethod("onTabSelected", arguments: index)
  }

  func hideTabShell() {
    lastShouldShowTabBar = false
    tabHostView?.isHidden = true
    tabHostView?.removeFromSuperview()
    tabHostView = nil
  }

  private func handleShowAlert(_ args: Any?, result: @escaping FlutterResult) {
    guard let dict = args as? [String: Any] else {
      result(nil)
      return
    }

    let title = dict["title"] as? String
    let message = dict["message"] as? String
    let cancelTitle = (dict["cancelTitle"] as? String) ?? "Cancel"
    let confirmTitle = (dict["confirmTitle"] as? String) ?? "OK"
    let isDestructive = (dict["isDestructive"] as? Bool) ?? false
    let singleAction = (dict["singleAction"] as? Bool) ?? false
    let themeMode = (dict["themeMode"] as? String) ?? "system"

    DispatchQueue.main.async { [weak self] in
      guard let self = self,
            let (window, fvc) = self.keyWindowAndFlutterController()
      else {
        result(nil)
        return
      }

      let topVC = self.topMostViewController(from: fvc)
      let alert = UIAlertController(
        title: title?.isEmpty == false ? title : nil,
        message: message?.isEmpty == false ? message : nil,
        preferredStyle: .alert
      )
      alert.overrideUserInterfaceStyle = Self.userInterfaceStyle(for: themeMode)

      var settled = false
      func finish(_ value: Bool?) {
        guard !settled else { return }
        settled = true
        result(value)
      }

      if !singleAction {
        alert.addAction(
          UIAlertAction(title: cancelTitle, style: .cancel) { _ in
            finish(false)
          }
        )
      }

      alert.addAction(
        UIAlertAction(
          title: confirmTitle,
          style: isDestructive ? .destructive : .default
        ) { _ in
          finish(true)
        }
      )

      if let popover = alert.popoverPresentationController {
        popover.sourceView = topVC.view
        popover.sourceRect = CGRect(
          x: window.bounds.midX,
          y: window.bounds.midY,
          width: 1,
          height: 1
        )
      }

      topVC.present(alert, animated: true)
    }
  }

  private func topMostViewController(from root: UIViewController) -> UIViewController {
    var current = root
    while let presented = current.presentedViewController {
      current = presented
    }
    return current
  }

  static func userInterfaceStyle(for mode: String) -> UIUserInterfaceStyle {
    switch mode {
    case "light":
      return .light
    case "dark":
      return .dark
    default:
      return .unspecified
    }
  }

  static func color(from raw: Any?) -> UIColor? {
    guard let number = raw as? NSNumber else { return nil }
    let argb = UInt64(bitPattern: number.int64Value)
    let alpha = CGFloat((argb >> 24) & 0xFF) / 255.0
    let red = CGFloat((argb >> 16) & 0xFF) / 255.0
    let green = CGFloat((argb >> 8) & 0xFF) / 255.0
    let blue = CGFloat(argb & 0xFF) / 255.0
    return UIColor(red: red, green: green, blue: blue, alpha: alpha)
  }
}

/// Transparent pass-through host overlay carrying a real UIKit `UITabBar`.
/// Never detaches `FlutterViewController` from `window.rootViewController`, and
/// positions the bar with pure frame geometry in `layoutSubviews()`:
/// - Compact portrait: centered floating `UITabBar` along the bottom safe area
/// - iPhone Duo (asymmetric left/right safe area bar with top==0) or wide
///   regular layouts: pinned compactly in the bottom-right corner
final class AppleNativeTabBarHostView: UIView, UITabBarDelegate {
  private let containerView = UIView()
  private let tabBar = UITabBar()
  private var tabKeys: [String] = []

  var onSelectTab: ((Int) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isOpaque = false
    isHidden = true

    containerView.backgroundColor = .clear
    containerView.layer.shadowColor = UIColor.black.cgColor
    containerView.layer.shadowOpacity = 0.14
    containerView.layer.shadowRadius = 18
    containerView.layer.shadowOffset = CGSize(width: 0, height: 6)

    tabBar.delegate = self
    tabBar.layer.cornerRadius = 28
    tabBar.layer.masksToBounds = true

    let appearance = UITabBarAppearance()
    appearance.configureWithDefaultBackground()
    tabBar.standardAppearance = appearance
    tabBar.scrollEdgeAppearance = appearance

    containerView.addSubview(tabBar)
    addSubview(containerView)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard !isHidden, alpha > 0.01 else {
      return nil
    }
    let containerPoint = convert(point, to: containerView)
    guard containerView.bounds.contains(containerPoint) else {
      return nil
    }
    return super.hitTest(point, with: event)
  }

  private var isDuoOrWideLayout: Bool {
    let insets = safeAreaInsets
    let asymmetricSideBar = insets.top == 0 && ((insets.left > 0) != (insets.right > 0))
    let wideBounds = bounds.width >= 560 || (bounds.width > bounds.height && bounds.width >= 480)
    return asymmetricSideBar || wideBounds || traitCollection.horizontalSizeClass == .regular
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else {
      return
    }
    let insets = safeAreaInsets
    let fittedHeight = tabBar.sizeThatFits(CGSize(width: 320, height: 64)).height
    let barHeight = max(54.0, fittedHeight.isFinite ? fittedHeight : 54.0)
    tabBar.layer.cornerRadius = min(28.0, barHeight / 2.0)

    let availableWidth = max(240.0, bounds.width - insets.left - insets.right - 32.0)
    let targetWidth = isDuoOrWideLayout
      ? min(312.0, availableWidth)
      : min(380.0, availableWidth)

    let x: CGFloat
    if isDuoOrWideLayout {
      x = max(insets.left + 16.0, bounds.width - insets.right - 16.0 - targetWidth)
    } else {
      x = insets.left + max(16.0, (bounds.width - insets.left - insets.right - targetWidth) / 2.0)
    }
    let y = max(insets.top + 8.0, bounds.height - insets.bottom - 6.0 - barHeight)

    containerView.frame = CGRect(x: x, y: y, width: targetWidth, height: barHeight)
    tabBar.frame = containerView.bounds
  }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    setNeedsLayout()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    setNeedsLayout()
  }

  func update(tabs: [[String: Any]], selectedIndex: Int, visible: Bool) {
    let incomingKeys = tabs.map {
      "\($0["id"] as? String ?? "")|\($0["title"] as? String ?? "")|\($0["symbol"] as? String ?? "")"
    }

    if incomingKeys != tabKeys {
      tabKeys = incomingKeys
      let items: [UITabBarItem] = tabs.enumerated().map { _, spec in
        let title = (spec["title"] as? String) ?? ""
        let symbol = (spec["symbol"] as? String) ?? "circle"
        let selectedSymbol = (spec["selectedSymbol"] as? String) ?? symbol
        return UITabBarItem(
          title: title,
          image: UIImage(systemName: symbol),
          selectedImage: UIImage(systemName: selectedSymbol)
        )
      }
      tabBar.setItems(items, animated: false)
    }

    if let items = tabBar.items,
       selectedIndex >= 0,
       selectedIndex < items.count,
       tabBar.selectedItem !== items[selectedIndex] {
      tabBar.selectedItem = items[selectedIndex]
    }

    isHidden = !visible
    if visible {
      setNeedsLayout()
    }
  }

  func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
    guard let index = tabBar.items?.firstIndex(of: item) else { return }
    onSelectTab?(index)
  }
}

// MARK: - Native UISwitch PlatformView

final class AppleNativeSwitchFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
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
}

private final class AppleNativeSwitchView: NSObject, FlutterPlatformView {
  private let containerView: UIView
  private let uiSwitch = UISwitch()
  private let channel: FlutterMethodChannel

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    containerView = UIView(frame: frame)
    containerView.backgroundColor = .clear
    containerView.isOpaque = false
    channel = FlutterMethodChannel(
      name: "jhentai/apple_native_switch_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    uiSwitch.translatesAutoresizingMaskIntoConstraints = false
    containerView.addSubview(uiSwitch)
    NSLayoutConstraint.activate([
      uiSwitch.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
      uiSwitch.centerYAnchor.constraint(equalTo: containerView.centerYAnchor),
    ])

    uiSwitch.addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)
    apply(args: args)

    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update" {
        self?.apply(args: call.arguments as? [String: Any])
      }
      result(nil)
    }
  }

  func view() -> UIView {
    containerView
  }

  @objc private func handleValueChanged() {
    channel.invokeMethod("onChanged", arguments: uiSwitch.isOn)
  }

  private func apply(args: [String: Any]?) {
    guard let args = args else { return }
    let value = (args["value"] as? Bool) ?? false
    let enabled = (args["enabled"] as? Bool) ?? true
    let themeMode = (args["themeMode"] as? String) ?? "system"
    let tintColor = AppleNativeShell.color(from: args["tintArgb"])

    containerView.overrideUserInterfaceStyle = AppleNativeShell.userInterfaceStyle(for: themeMode)
    if uiSwitch.isOn != value {
      uiSwitch.setOn(value, animated: true)
    }
    uiSwitch.isEnabled = enabled
    uiSwitch.onTintColor = tintColor
  }
}

// MARK: - Native UISlider PlatformView

final class AppleNativeSliderFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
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
}

private final class AppleNativeSliderView: NSObject, FlutterPlatformView {
  private let containerView: UIView
  private let slider = UISlider()
  private let channel: FlutterMethodChannel
  private var divisions: Int = 0
  private var isDragging = false

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    containerView = UIView(frame: frame)
    containerView.backgroundColor = .clear
    containerView.isOpaque = false
    channel = FlutterMethodChannel(
      name: "jhentai/apple_native_slider_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    slider.translatesAutoresizingMaskIntoConstraints = false
    containerView.addSubview(slider)
    NSLayoutConstraint.activate([
      slider.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
      slider.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
      slider.centerYAnchor.constraint(equalTo: containerView.centerYAnchor),
    ])

    slider.addTarget(self, action: #selector(handleTouchDown), for: .touchDown)
    slider.addTarget(self, action: #selector(handleValueChanged), for: .valueChanged)
    slider.addTarget(
      self,
      action: #selector(handleTouchEnd),
      for: [.touchUpInside, .touchUpOutside, .touchCancel]
    )

    apply(args: args)

    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update" {
        self?.apply(args: call.arguments as? [String: Any])
      }
      result(nil)
    }
  }

  func view() -> UIView {
    containerView
  }

  private func quantized(_ raw: Float) -> Double {
    guard divisions > 0 else { return Double(raw) }
    let minVal = slider.minimumValue
    let maxVal = slider.maximumValue
    let span = maxVal - minVal
    guard span > 0 else { return Double(raw) }
    let step = span / Float(divisions)
    let rounded = minVal + (round((raw - minVal) / step) * step)
    return Double(min(max(rounded, minVal), maxVal))
  }

  @objc private func handleTouchDown() {
    isDragging = true
    channel.invokeMethod("onChangeStart", arguments: quantized(slider.value))
  }

  @objc private func handleValueChanged() {
    let val = quantized(slider.value)
    if divisions > 0 {
      slider.value = Float(val)
    }
    channel.invokeMethod("onChanged", arguments: val)
  }

  @objc private func handleTouchEnd() {
    isDragging = false
    channel.invokeMethod("onChangeEnd", arguments: quantized(slider.value))
  }

  private func apply(args: [String: Any]?) {
    guard let args = args else { return }
    let minVal = Float((args["min"] as? Double) ?? 0.0)
    let maxVal = Float((args["max"] as? Double) ?? 1.0)
    let value = Float((args["value"] as? Double) ?? 0.0)
    divisions = (args["divisions"] as? Int) ?? 0
    let enabled = (args["enabled"] as? Bool) ?? true
    let themeMode = (args["themeMode"] as? String) ?? "system"
    let tintColor = AppleNativeShell.color(from: args["tintArgb"])

    containerView.overrideUserInterfaceStyle = AppleNativeShell.userInterfaceStyle(for: themeMode)
    slider.minimumValue = minVal
    slider.maximumValue = max(maxVal, minVal + 0.0001)
    if !isDragging {
      slider.value = min(max(value, slider.minimumValue), slider.maximumValue)
    }
    slider.isEnabled = enabled
    slider.minimumTrackTintColor = tintColor
  }
}

// MARK: - Native UIButton PlatformView

final class AppleNativeButtonFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    AppleNativeButtonView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

private final class AppleNativeButtonView: NSObject, FlutterPlatformView {
  private let containerView: UIView
  private let button: UIButton
  private let channel: FlutterMethodChannel

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    containerView = UIView(frame: frame)
    containerView.backgroundColor = .clear
    containerView.isOpaque = false
    let initialKind = (args?["kind"] as? String) ?? "text"
    let initialCompact = (args?["compact"] as? Bool) ?? false
    button = UIButton(
      configuration: Self.makeConfiguration(kind: initialKind, compact: initialCompact)
    )
    channel = FlutterMethodChannel(
      name: "jhentai/apple_native_button_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    button.frame = containerView.bounds
    button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    button.backgroundColor = .clear
    containerView.addSubview(button)

    button.addTarget(self, action: #selector(handlePressed), for: .touchUpInside)
    apply(args: args)

    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update" {
        self?.apply(args: call.arguments as? [String: Any])
      }
      result(nil)
    }
  }

  func view() -> UIView {
    containerView
  }

  @objc private func handlePressed() {
    channel.invokeMethod("pressed", arguments: nil)
  }

  private func apply(args: [String: Any]?) {
    guard let args = args else { return }
    let kind = (args["kind"] as? String) ?? "text"
    let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let symbol = args["symbol"] as? String
    let iconSize = CGFloat((args["iconSize"] as? Double) ?? 18.0)
    let compact = (args["compact"] as? Bool) ?? false
    let enabled = (args["enabled"] as? Bool) ?? true
    let themeMode = (args["themeMode"] as? String) ?? "system"
    let tintColor = AppleNativeShell.color(from: args["tintArgb"])
    let foregroundColor = AppleNativeShell.color(from: args["foregroundArgb"])

    containerView.overrideUserInterfaceStyle = AppleNativeShell.userInterfaceStyle(for: themeMode)
    button.isEnabled = enabled

    var config = Self.makeConfiguration(kind: kind, compact: compact)

    if let title = title, !title.isEmpty {
      config.title = title
      config.titleLineBreakMode = .byTruncatingTail
      var container = AttributeContainer()
      container.font = UIFont.systemFont(
        ofSize: compact ? 13 : 15,
        weight: kind == "filled" ? .semibold : .medium
      )
      config.attributedTitle = AttributedString(title, attributes: container)
    } else {
      config.title = nil
    }

    if let symbol = symbol, !symbol.isEmpty {
      let symbolConfig = UIImage.SymbolConfiguration(
        pointSize: max(12.0, min(iconSize, 26.0)),
        weight: .medium
      )
      config.image = UIImage(systemName: symbol, withConfiguration: symbolConfig)
      config.imagePadding = (title?.isEmpty == false) ? 6 : 0
    } else {
      config.image = nil
    }

    if kind == "icon" {
      config.cornerStyle = .capsule
      let inset: CGFloat = compact ? 2 : 6
      config.contentInsets = NSDirectionalEdgeInsets(
        top: inset,
        leading: inset,
        bottom: inset,
        trailing: inset
      )
    } else {
      config.cornerStyle = .capsule
    }

    if kind == "filled" {
      if let tintColor = tintColor {
        config.baseBackgroundColor = tintColor
      }
      if let foregroundColor = foregroundColor {
        config.baseForegroundColor = foregroundColor
      }
    } else {
      if let fg = foregroundColor ?? tintColor {
        config.baseForegroundColor = fg
      }
      if let tintColor = tintColor, kind == "tonal" || kind == "elevated" {
        config.baseBackgroundColor = tintColor.withAlphaComponent(0.16)
      }
    }

    button.configuration = config
  }

  private static func makeConfiguration(kind: String, compact: Bool) -> UIButton.Configuration {
    if #available(iOS 26.0, *) {
      switch kind {
      case "filled":
        return .prominentGlass()
      case "text":
        return .plain()
      case "icon":
        return compact ? .plain() : .glass()
      default:
        return .glass()
      }
    } else {
      switch kind {
      case "filled":
        return .filled()
      case "tonal", "elevated":
        return .tinted()
      case "outlined":
        return .bordered()
      default:
        return .plain()
      }
    }
  }
}

// MARK: - Native UIMenu Button PlatformView

final class AppleNativeMenuButtonFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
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
}

private final class AppleNativeMenuButtonView: NSObject, FlutterPlatformView {
  private let containerView: UIView
  private let button = UIButton(type: .system)
  private let channel: FlutterMethodChannel

  init(
    frame: CGRect,
    viewId: Int64,
    args: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    containerView = UIView(frame: frame)
    containerView.backgroundColor = .clear
    containerView.isOpaque = false
    channel = FlutterMethodChannel(
      name: "jhentai/apple_native_menu_button_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    button.frame = containerView.bounds
    button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    button.showsMenuAsPrimaryAction = true
    button.backgroundColor = .clear
    containerView.addSubview(button)

    apply(args: args)

    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update" {
        self?.apply(args: call.arguments as? [String: Any])
      }
      result(nil)
    }
  }

  func view() -> UIView {
    containerView
  }

  private func apply(args: [String: Any]?) {
    guard let args = args else { return }
    let enabled = (args["enabled"] as? Bool) ?? true
    let themeMode = (args["themeMode"] as? String) ?? "system"
    let rawItems = (args["items"] as? [[String: Any]]) ?? []

    containerView.overrideUserInterfaceStyle = AppleNativeShell.userInterfaceStyle(for: themeMode)
    button.isEnabled = enabled

    let actions: [UIAction] = rawItems.map { spec in
      let index = (spec["index"] as? Int) ?? 0
      let title = (spec["title"] as? String) ?? ""
      let symbol = spec["symbol"] as? String
      let selected = (spec["selected"] as? Bool) ?? false
      let destructive = (spec["destructive"] as? Bool) ?? false
      let itemEnabled = (spec["enabled"] as? Bool) ?? true

      let image = symbol.flatMap { UIImage(systemName: $0) }
      var attributes: UIMenuElement.Attributes = []
      if destructive {
        attributes.insert(.destructive)
      }
      if !itemEnabled {
        attributes.insert(.disabled)
      }
      return UIAction(
        title: title,
        image: image,
        attributes: attributes,
        state: selected ? .on : .off
      ) { [weak self] _ in
        self?.channel.invokeMethod("selected", arguments: index)
      }
    }

    button.menu = UIMenu(title: "", children: actions)
  }
}
