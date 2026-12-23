package cn.campusatlas.campus_atlas

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONArray

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "cn.campusatlas/scene_webview",
            AndroidSceneWebViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
        // Dart 端启动时核对 --flavor 与 dart-define 的 CAMPUS_ENV 一致，防止 prod 包混入 dev 配置。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cn.campusatlas/build")
            .setMethodCallHandler { call, result ->
                if (call.method == "buildEnv") result.success(getString(R.string.campus_env))
                else result.notImplemented()
            }
    }
}

class AndroidSceneWebViewFactory(
    private val messenger: BinaryMessenger
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        return AndroidSceneWebView(context, viewId, args, messenger)
    }
}

@SuppressLint("SetJavaScriptEnabled")
class AndroidSceneWebView(
    context: Context,
    viewId: Int,
    args: Any?,
    messenger: BinaryMessenger
) : PlatformView {
    private val webView: WebView = WebView(context)
    private val channel = MethodChannel(messenger, "cn.campusatlas/scene_webview_$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())

    // The loopback asset server picks a random port once; every later page must stay on it.
    private var pinnedPort: Int = -1

    private fun loopbackPort(rawUrl: String?): Int = try {
        java.net.URI(rawUrl).port
    } catch (_: Exception) {
        -1
    }

    private fun isAllowedLoopbackUrl(rawUrl: String?): Boolean {
        if (rawUrl.isNullOrBlank()) return false
        if (rawUrl.contains('\\')) return false
        return try {
            val androidUri = android.net.Uri.parse(rawUrl)
            val javaUri = java.net.URI(rawUrl)
            val port = javaUri.port
            androidUri.scheme == "http" &&
                javaUri.scheme == "http" &&
                androidUri.host == "127.0.0.1" &&
                javaUri.host == "127.0.0.1" &&
                androidUri.userInfo.isNullOrEmpty() &&
                javaUri.rawUserInfo == null &&
                port in 1..65535 &&
                androidUri.port == port &&
                javaUri.rawAuthority == "127.0.0.1:$port" &&
                androidUri.encodedAuthority == "127.0.0.1:$port" &&
                (pinnedPort == -1 || port == pinnedPort)
        } catch (_: Exception) {
            false
        }
    }

    /// Only the scene page itself may talk to Flutter, not other documents on the same server.
    private fun isScenePage(rawUrl: String?): Boolean =
        isAllowedLoopbackUrl(rawUrl) && android.net.Uri.parse(rawUrl).path == "/scene.html"

    private fun loadPinned(url: String) {
        if (pinnedPort == -1) pinnedPort = loopbackPort(url)
        webView.loadUrl(url)
    }

    init {
        webView.setBackgroundColor(Color.TRANSPARENT)
        webView.isVerticalScrollBarEnabled = false
        webView.isHorizontalScrollBarEnabled = false
        webView.overScrollMode = View.OVER_SCROLL_NEVER
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                if (request?.isForMainFrame != true) return true
                return !isScenePage(request.url?.toString())
            }
        }
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            cacheMode = WebSettings.LOAD_NO_CACHE
            mediaPlaybackRequiresUserGesture = false
        }
        webView.addJavascriptInterface(object {
            @JavascriptInterface
            fun postMessage(msg: String) {
                mainHandler.post {
                    if (isScenePage(webView.url)) {
                        channel.invokeMethod("onEvent", msg)
                    }
                }
            }
        }, "CampusBridge")

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "loadUrl" -> {
                    val url = call.arguments as? String
                    if (isScenePage(url)) {
                        loadPinned(url!!)
                        result.success(null)
                    } else {
                        result.error("rejected", "only the loopback scene page may be loaded", null)
                    }
                }
                "sendConfig" -> {
                    val jsonStr = call.arguments as? String
                    if (!jsonStr.isNullOrEmpty() && isScenePage(webView.url)) {
                        val wrapped = JSONArray().put(jsonStr).toString()
                        webView.evaluateJavascript(
                            "if(window.receiveCampusConfig){window.receiveCampusConfig(($wrapped)[0]);}",
                            null
                        )
                        result.success(null)
                    } else {
                        result.error("rejected", "current page is not the loopback scene", null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val params = args as? Map<*, *>
        val initialUrl = params?.get("url") as? String
        if (isScenePage(initialUrl)) {
            loadPinned(initialUrl!!)
        }
    }

    override fun getView(): View = webView

    override fun dispose() {
        channel.setMethodCallHandler(null)
        webView.stopLoading()
        webView.removeJavascriptInterface("CampusBridge")
        webView.destroy()
    }
}
