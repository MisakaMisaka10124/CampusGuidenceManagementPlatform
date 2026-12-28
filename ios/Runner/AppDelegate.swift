import Flutter
import UIKit
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CampusNativePlatformViews") {
      registrar.register(
        AppleLiquidGlassFactory(messenger: registrar.messenger()),
        withId: "cn.campusatlas/liquid_glass"
      )
      registrar.register(
        CampusSceneWebViewFactory(messenger: registrar.messenger()),
        withId: "cn.campusatlas/scene_webview"
      )
      registrar.register(
        AppleGlassGroupFactory(messenger: registrar.messenger()),
        withId: "cn.campusatlas/liquid_glass_group"
      )
      // Dart checks at launch that the scheme's CAMPUS_ENV matches the dart-define config.
      let buildChannel = FlutterMethodChannel(name: "cn.campusatlas/build", binaryMessenger: registrar.messenger())
      buildChannel.setMethodCallHandler { call, result in
        if call.method == "buildEnv" {
          result(Bundle.main.object(forInfoDictionaryKey: "CampusEnv") as? String)
        } else if call.method == "appVersion" {
          result(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }
}

// MARK: - Apple Official Liquid Glass Material (iOS 26+ UIGlassEffect, fallback UIBlurEffect)
final class AppleLiquidGlassFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return AppleLiquidGlassPlatformView(frame: frame, viewId: viewId, args: args, messenger: messenger)
  }
}

final class AppleLiquidGlassPlatformView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let effectView: UIVisualEffectView
  private let isDark: Bool
  private let alpha: CGFloat?
  private let explicitTint: UIColor?
  private let interactive: Bool
  private var observers: [NSObjectProtocol] = []

  init(frame: CGRect, viewId: Int64, args: Any?, messenger: FlutterBinaryMessenger) {
    container = UIView(frame: frame)
    container.backgroundColor = .clear
    container.isUserInteractionEnabled = false

    let params = args as? [String: Any]
    let radius = CGFloat((params?["radius"] as? NSNumber)?.doubleValue ?? 24.0)
    // 深浅色以 Flutter 侧的明暗设置为唯一来源，原生层不另读系统外观
    isDark = (params?["dark"] as? Bool) ?? false
    alpha = (params?["alpha"] as? NSNumber).map { CGFloat(truncating: $0) }
    interactive = (params?["interactive"] as? Bool) ?? false
    // Dart 侧 Color.toARGB32()：0xAARRGGBB（NSNumber 可能为 Int64/UInt32，统一按位取）
    explicitTint = (params?["tint"] as? NSNumber).map { n in
      let v = UInt32(truncatingIfNeeded: n.int64Value)
      return UIColor(
        red: CGFloat((v >> 16) & 0xFF) / 255,
        green: CGFloat((v >> 8) & 0xFF) / 255,
        blue: CGFloat(v & 0xFF) / 255,
        alpha: CGFloat((v >> 24) & 0xFF) / 255)
    }

    effectView = UIVisualEffectView(effect: nil)
    effectView.frame = container.bounds
    effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    effectView.clipsToBounds = true
    effectView.layer.cornerRadius = radius
    effectView.layer.cornerCurve = .continuous
    effectView.overrideUserInterfaceStyle = isDark ? .dark : .light
    container.addSubview(effectView)
    super.init()
    applyEffect(animated: false)

    let center = NotificationCenter.default
    for name in [UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                 UIAccessibility.reduceMotionStatusDidChangeNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        self?.applyEffect(animated: true)
      })
    }
  }

  private var tint: UIColor? {
    if let t = explicitTint { return t }
    guard let a = alpha else { return nil }
    return (isDark ? UIColor(white: 0.16, alpha: 1) : UIColor.white).withAlphaComponent(min(max(a, 0), 1))
  }

  /// 降低透明度时改用不透明实底；减弱动态效果时切换不做过渡动画。
  private func applyEffect(animated: Bool) {
    let apply = { [self] in
      if UIAccessibility.isReduceTransparencyEnabled {
        effectView.effect = nil
        effectView.contentView.backgroundColor = isDark ? UIColor(white: 0.11, alpha: 1) : UIColor(white: 0.97, alpha: 1)
        return
      }
      if #available(iOS 26.0, *) {
        let glass = UIGlassEffect()
        glass.tintColor = tint
        // 该视图本身不接收触摸（交由 Flutter 手势处理），按压形变由 Dart 侧 _PressScale 提供；
        // 此属性仅在将来该层可交互时生效，保留以便与系统交互玻璃一致。
        glass.isInteractive = interactive
        effectView.effect = glass
        effectView.contentView.backgroundColor = .clear
      } else {
        effectView.effect = UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemUltraThinMaterialLight)
        effectView.contentView.backgroundColor = tint ?? .clear
      }
    }
    if animated && !UIAccessibility.isReduceMotionEnabled {
      UIView.animate(withDuration: 0.25, animations: apply)
    } else {
      UIView.performWithoutAnimation(apply)
    }
  }

  func view() -> UIView {
    return container
  }

  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
  }
}

// MARK: - Metal-Accelerated WKWebView 3D Campus WebGL2 Scene
final class CampusSceneWebViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return CampusSceneWebView(frame: frame, viewId: viewId, args: args, messenger: messenger)
  }
}

final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
  weak var delegate: WKScriptMessageHandler?
  init(_ delegate: WKScriptMessageHandler) {
    self.delegate = delegate
    super.init()
  }
  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    delegate?.userContentController(userContentController, didReceive: message)
  }
}

final class CampusSceneWebView: NSObject, FlutterPlatformView, WKScriptMessageHandler, WKNavigationDelegate {
  private let webView: WKWebView
  private let channel: FlutterMethodChannel
  // The loopback asset server picks a random port; every page must stay on the pinned one.
  // Only Dart (loadUrl) may move the pin, e.g. after the asset server restarts on a new port.
  private var pinnedPort: Int?
  private var lastSceneURL: URL?
  private var terminationReloads = 0
  private static let maxTerminationReloads = 3
  private var readyToken = 0
  private static let sceneStableSeconds: TimeInterval = 30

  private static func isSceneURL(_ url: URL?) -> Bool {
    guard isAllowedLoopback(url),
          let comps = url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) else {
      return false
    }
    return comps.path == "/scene.html"
  }

  private func isScenePage(_ url: URL?) -> Bool {
    guard Self.isSceneURL(url) else { return false }
    return pinnedPort == nil || url?.port == pinnedPort
  }

  private func loadPinned(_ url: URL) {
    pinnedPort = url.port
    lastSceneURL = url
    webView.load(URLRequest(url: url))
  }

  private static func isAllowedLoopback(_ url: URL?) -> Bool {
    guard let u = url,
          let comps = URLComponents(url: u, resolvingAgainstBaseURL: false),
          comps.scheme == "http",
          comps.host == "127.0.0.1",
          comps.user == nil,
          comps.password == nil,
          let port = comps.port,
          (1...65535).contains(port) else {
      return false
    }
    return true
  }

  init(frame: CGRect, viewId: Int64, args: Any?, messenger: FlutterBinaryMessenger) {
    let contentController = WKUserContentController()
    let bridgeScript = WKUserScript(
      source: "window.CampusBridge = { postMessage: function(msg) { window.webkit.messageHandlers.CampusBridge.postMessage(String(msg)); } };",
      injectionTime: .atDocumentStart,
      forMainFrameOnly: true
    )
    contentController.addUserScript(bridgeScript)

    let config = WKWebViewConfiguration()
    config.userContentController = contentController
    config.allowsInlineMediaPlayback = true

    webView = WKWebView(frame: frame, configuration: config)
    webView.isOpaque = false
    webView.backgroundColor = .clear
    webView.scrollView.isScrollEnabled = false
    webView.scrollView.bounces = false
    webView.scrollView.contentInsetAdjustmentBehavior = .never

    channel = FlutterMethodChannel(
      name: "cn.campusatlas/scene_webview_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()

    webView.navigationDelegate = self
    contentController.add(WeakScriptHandler(self), name: "CampusBridge")
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "loadUrl":
        if let urlStr = call.arguments as? String,
           let url = URL(string: urlStr),
           Self.isSceneURL(url) {
          self.loadPinned(url)
          result(nil)
        } else {
          result(FlutterError(code: "rejected", message: "only the loopback scene page may be loaded", details: nil))
        }
      case "sendConfig":
        if let jsonStr = call.arguments as? String,
           self.isScenePage(self.webView.url) {
          let encoded = (try? JSONSerialization.data(withJSONObject: [jsonStr]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"{}\"]"
          let js = "(function(){if(!window.receiveCampusConfig)return false;window.receiveCampusConfig((\(encoded))[0]);return true;})()"
          self.webView.evaluateJavaScript(js) { applied, _ in
            if (applied as? Bool) == true {
              result(nil)
            } else {
              result(FlutterError(code: "not_ready", message: "scene page has not finished loading", details: nil))
            }
          }
        } else {
          result(FlutterError(code: "rejected", message: "current page is not the loopback scene", details: nil))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    if let params = args as? [String: Any],
       let initialUrl = params["url"] as? String,
       let url = URL(string: initialUrl),
       isScenePage(url) {
      loadPinned(url)
    }
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if navigationAction.targetFrame?.isMainFrame == true, isScenePage(navigationAction.request.url) {
      decisionHandler(.allow)
    } else {
      decisionHandler(.cancel)
    }
  }

  // 资源服务器返回 404/500 时 WebKit 不算加载失败，主框架要按状态码自己回报
  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
  ) {
    if navigationResponse.isForMainFrame,
       let http = navigationResponse.response as? HTTPURLResponse,
       http.statusCode >= 400 {
      decisionHandler(.cancel)
      channel.invokeMethod("onLoadError", arguments: "HTTP \(http.statusCode)")
      return
    }
    decisionHandler(.allow)
  }

  // iOS may kill the WebContent process under memory pressure, leaving a blank scene.
  // If it dies before the first commit, webView.url is nil and reload() would do nothing.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard terminationReloads < Self.maxTerminationReloads else {
      channel.invokeMethod("onLoadError", arguments: "web content process terminated repeatedly")
      return
    }
    terminationReloads += 1
    readyToken += 1
    if isScenePage(webView.url) {
      webView.reload()
    } else if let url = lastSceneURL, isScenePage(url) {
      webView.load(URLRequest(url: url))
    }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    reportLoadFailure(error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    reportLoadFailure(error)
  }

  private func reportLoadFailure(_ error: Error) {
    let ns = error as NSError
    // 被新的导航取代或被导航策略拦截不算加载失败
    if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
    if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
    channel.invokeMethod("onLoadError", arguments: ns.localizedDescription)
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    let origin = message.frameInfo.securityOrigin
    guard message.name == "CampusBridge",
          message.frameInfo.isMainFrame,
          origin.protocol == "http",
          origin.host == "127.0.0.1",
          origin.port > 0,
          origin.port == pinnedPort,
          isScenePage(message.frameInfo.request.url),
          let body = message.body as? String else {
      return
    }
    // 计数只限制连续崩溃：页面加载完不算数，场景发出 ready 且稳定一段时间没再崩溃才清零
    if let data = body.data(using: .utf8),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       obj["kind"] as? String == "ready" {
      readyToken += 1
      let token = readyToken
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.sceneStableSeconds) { [weak self] in
        guard let self = self, token == self.readyToken else { return }
        self.terminationReloads = 0
      }
    }
    channel.invokeMethod("onEvent", arguments: body)
  }

  func view() -> UIView {
    return webView
  }

  deinit {
    channel.setMethodCallHandler(nullHandler)
    webView.navigationDelegate = nil
    webView.configuration.userContentController.removeScriptMessageHandler(forName: "CampusBridge")
  }

  private let nullHandler: FlutterMethodCallHandler? = nil
}

// MARK: - Liquid Glass group: one platform view hosting several glass shapes and native glass buttons
// 一组相邻的玻璃形状共用一个原生容器（iOS 26 UIGlassContainerEffect，系统负责相邻形状的融合），
// 替代「每块玻璃一个 PlatformView」。形状由 Dart 每帧按需下发；按钮是原生 UIButton，点击经 MethodChannel 回 Dart。
final class AppleGlassGroupFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    return AppleGlassGroupPlatformView(frame: frame, viewId: viewId, messenger: messenger)
  }
}

/// 只有按钮区域接收触摸，其余位置返回 nil 让触摸穿透；按钮重叠时取最上层的那个。
private final class GlassGroupContainerView: UIView {
  var buttons: () -> [UIButton] = { [] }
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard !isHidden, isUserInteractionEnabled, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
    for b in buttons().reversed() where !b.isHidden && b.isEnabled && b.alpha > 0.01 {
      let local = convert(point, to: b)
      if b.point(inside: local, with: event) { return b }
    }
    return nil
  }
}

final class AppleGlassGroupPlatformView: NSObject, FlutterPlatformView {
  private let container = GlassGroupContainerView()
  private let host = UIVisualEffectView(effect: nil)
  private let channel: FlutterMethodChannel
  private var panels: [String: UIVisualEffectView] = [:]
  private var buttons: [String: UIButton] = [:]
  private var buttonStyles: [String: String] = [:]
  private var lastSpecs: [[String: Any]] = []
  private var observers: [NSObjectProtocol] = []

  init(frame: CGRect, viewId: Int64, messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "cn.campusatlas/liquid_glass_group/\(viewId)", binaryMessenger: messenger)
    super.init()
    container.frame = frame
    container.backgroundColor = .clear
    host.frame = container.bounds
    host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    container.addSubview(host)
    // 按子视图层级顺序返回（越靠后越在上层），命中测试据此逆序查找
    container.buttons = { [weak self] in
      self?.host.contentView.subviews.compactMap { $0 as? UIButton } ?? []
    }
    applyContainerEffect()

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      if call.method == "setShapes", let list = call.arguments as? [[String: Any]] {
        self.lastSpecs = list
        self.apply(list)
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    let center = NotificationCenter.default
    for name in [UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                 UIAccessibility.reduceMotionStatusDidChangeNotification] {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        self.applyContainerEffect()
        self.panels.values.forEach { $0.removeFromSuperview() }
        self.buttons.values.forEach { $0.removeFromSuperview() }
        self.panels.removeAll()
        self.buttons.removeAll()
        self.buttonStyles.removeAll()
        self.apply(self.lastSpecs)
      })
    }
  }

  func view() -> UIView { container }

  deinit {
    channel.setMethodCallHandler(nil)
    observers.forEach(NotificationCenter.default.removeObserver)
  }

  private func applyContainerEffect() {
    if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
      let effect = UIGlassContainerEffect()
      effect.spacing = 12
      host.effect = effect
    } else {
      host.effect = nil
    }
  }

  private static func number(_ v: Any?) -> CGFloat { CGFloat((v as? NSNumber)?.doubleValue ?? 0) }

  private static func color(_ v: Any?) -> UIColor? {
    guard let n = v as? NSNumber else { return nil }
    let argb = UInt32(truncatingIfNeeded: n.int64Value)
    return UIColor(red: CGFloat((argb >> 16) & 0xFF) / 255, green: CGFloat((argb >> 8) & 0xFF) / 255,
                   blue: CGFloat(argb & 0xFF) / 255, alpha: CGFloat((argb >> 24) & 0xFF) / 255)
  }

  private func apply(_ list: [[String: Any]]) {
    var seen = Set<String>()
    for spec in list {
      guard let key = spec["key"] as? String else { continue }
      seen.insert(key)
      let frame = CGRect(x: Self.number(spec["x"]), y: Self.number(spec["y"]),
                         width: Self.number(spec["w"]), height: Self.number(spec["h"]))
      let radius = Self.number(spec["r"])
      let dark = (spec["dark"] as? Bool) ?? false
      let tint = Self.color(spec["tint"])
      let view: UIView
      if let symbol = spec["symbol"] as? String {
        // 同一个 key 从面板换成按钮时先移除旧面板，否则旧视图残留在原位
        if let old = panels.removeValue(forKey: key) { old.removeFromSuperview() }
        let button = buttons[key] ?? makeButton(key)
        let active = (spec["active"] as? Bool) ?? false
        // 形状逐帧下发，样式没变就不重建 configuration，避免每帧重新布局按钮
        let styleKey = "\(symbol)|\(dark)|\(active)|\(tint?.description ?? "-")|\(UIAccessibility.isReduceTransparencyEnabled)"
        if buttonStyles[key] != styleKey {
          configure(button, symbol: symbol, dark: dark, tint: tint, active: active)
          buttonStyles[key] = styleKey
        }
        view = button
      } else {
        if let old = buttons.removeValue(forKey: key) {
          old.removeFromSuperview()
          buttonStyles[key] = nil
        }
        let panel = panels[key] ?? makePanel(key)
        style(panel, dark: dark, tint: tint, alpha: (spec["alpha"] as? NSNumber).map { CGFloat(truncating: $0) })
        view = panel
      }
      view.overrideUserInterfaceStyle = dark ? .dark : .light
      view.layer.cornerRadius = radius
      view.layer.cornerCurve = .continuous
      // 位置由 Flutter 逐帧驱动，这里不再叠加动画
      if view.frame != frame { view.frame = frame }
    }
    for (key, v) in panels where !seen.contains(key) { v.removeFromSuperview(); panels[key] = nil }
    for (key, b) in buttons where !seen.contains(key) {
      b.removeFromSuperview()
      buttons[key] = nil
      buttonStyles[key] = nil
    }
  }

  private func makePanel(_ key: String) -> UIVisualEffectView {
    let v = UIVisualEffectView(effect: nil)
    v.clipsToBounds = true
    v.isUserInteractionEnabled = false
    host.contentView.addSubview(v)
    panels[key] = v
    return v
  }

  private func style(_ v: UIVisualEffectView, dark: Bool, tint: UIColor?, alpha: CGFloat?) {
    if UIAccessibility.isReduceTransparencyEnabled {
      v.effect = nil
      v.contentView.backgroundColor = dark ? UIColor(white: 0.11, alpha: 1) : UIColor(white: 0.97, alpha: 1)
      return
    }
    let fill = tint ?? alpha.map { (dark ? UIColor(white: 0.16, alpha: 1) : UIColor.white).withAlphaComponent(min(max($0, 0), 1)) }
    if #available(iOS 26.0, *) {
      if !(v.effect is UIGlassEffect) || (v.effect as? UIGlassEffect)?.tintColor != fill {
        let glass = UIGlassEffect()
        glass.tintColor = fill
        v.effect = glass
      }
      v.contentView.backgroundColor = .clear
    } else {
      // 面板按 key 复用，切换深浅色时必须换掉旧的材质
      if !(v.effect is UIBlurEffect) || v.tag != (dark ? 2 : 1) {
        v.effect = UIBlurEffect(style: dark ? .systemThinMaterialDark : .systemUltraThinMaterialLight)
        v.tag = dark ? 2 : 1
      }
      v.contentView.backgroundColor = fill ?? .clear
    }
  }

  private func makeButton(_ key: String) -> UIButton {
    let b = UIButton(type: .system)
    // 无障碍语义由 Flutter 侧提供，原生按钮不重复朗读
    b.accessibilityElementsHidden = true
    b.addAction(UIAction { [weak self] _ in
      self?.channel.invokeMethod("tap", arguments: key)
    }, for: .touchUpInside)
    host.contentView.addSubview(b)
    buttons[key] = b
    return b
  }

  private func configure(_ b: UIButton, symbol: String, dark: Bool, tint: UIColor?, active: Bool) {
    let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
    let fg: UIColor = dark ? .white : UIColor(white: 0.08, alpha: 1)
    var cfg: UIButton.Configuration
    if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
      cfg = active ? .prominentGlass() : .glass()
      if let tint { cfg.baseBackgroundColor = tint }
    } else {
      cfg = .plain()
      var bg = UIBackgroundConfiguration.clear()
      if UIAccessibility.isReduceTransparencyEnabled {
        bg.backgroundColor = dark ? UIColor(white: 0.11, alpha: 1) : UIColor(white: 0.97, alpha: 1)
      } else {
        bg.visualEffect = UIBlurEffect(style: dark ? .systemThinMaterialDark : .systemUltraThinMaterialLight)
        bg.backgroundColor = active ? tint : nil
      }
      cfg.background = bg
    }
    cfg.image = image
    cfg.baseForegroundColor = fg
    cfg.cornerStyle = .capsule
    b.configuration = cfg
  }
}
