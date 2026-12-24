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
      // Dart checks at launch that the scheme's CAMPUS_ENV matches the dart-define config.
      let buildChannel = FlutterMethodChannel(name: "cn.campusatlas/build", binaryMessenger: registrar.messenger())
      buildChannel.setMethodCallHandler { call, result in
        if call.method == "buildEnv" {
          result(Bundle.main.object(forInfoDictionaryKey: "CampusEnv") as? String)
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
    terminationReloads = 0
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

  // iOS may kill the WebContent process under memory pressure, leaving a blank scene.
  // If it dies before the first commit, webView.url is nil and reload() would do nothing.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard terminationReloads < Self.maxTerminationReloads else { return }
    terminationReloads += 1
    if isScenePage(webView.url) {
      webView.reload()
    } else if let url = lastSceneURL, isScenePage(url) {
      webView.load(URLRequest(url: url))
    }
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
