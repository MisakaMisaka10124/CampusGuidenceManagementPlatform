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

  init(frame: CGRect, viewId: Int64, args: Any?, messenger: FlutterBinaryMessenger) {
    container = UIView(frame: frame)
    container.backgroundColor = .clear
    container.isUserInteractionEnabled = false

    let params = args as? [String: Any]
    let radius = CGFloat((params?["radius"] as? NSNumber)?.doubleValue ?? 24.0)
    let isDark = (params?["dark"] as? Bool) ?? false

    let visualEffect: UIVisualEffect
    if #available(iOS 26.0, *) {
      let glass = UIGlassEffect()
      visualEffect = glass
    } else {
      visualEffect = UIBlurEffect(style: isDark ? .systemThinMaterialDark : .systemUltraThinMaterialLight)
    }

    effectView = UIVisualEffectView(effect: visualEffect)
    effectView.frame = container.bounds
    effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    effectView.clipsToBounds = true
    effectView.layer.cornerRadius = radius
    effectView.layer.cornerCurve = .continuous
    effectView.overrideUserInterfaceStyle = isDark ? .dark : .light
    container.addSubview(effectView)
    super.init()
  }

  func view() -> UIView {
    return container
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
  // The loopback asset server picks a random port once; every later page must stay on it.
  private var pinnedPort: Int?

  private func isScenePage(_ url: URL?) -> Bool {
    guard Self.isAllowedLoopback(url),
          let comps = url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }),
          comps.path == "/scene.html" else {
      return false
    }
    return pinnedPort == nil || comps.port == pinnedPort
  }

  private func loadPinned(_ url: URL) {
    if pinnedPort == nil { pinnedPort = url.port }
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
           self.isScenePage(url) {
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
          let js = "if(window.receiveCampusConfig){window.receiveCampusConfig((\(encoded))[0]);}"
          self.webView.evaluateJavaScript(js, completionHandler: nil)
          result(nil)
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
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if isScenePage(webView.url) {
      webView.reload()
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
