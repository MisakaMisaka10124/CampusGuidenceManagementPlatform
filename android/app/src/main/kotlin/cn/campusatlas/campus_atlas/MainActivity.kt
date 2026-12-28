package cn.campusatlas.campus_atlas

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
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
                when (call.method) {
                    "buildEnv" -> result.success(getString(R.string.campus_env))
                    "appVersion" -> result.success(
                        try {
                            packageManager.getPackageInfo(packageName, 0).versionName
                        } catch (_: Exception) {
                            null
                        }
                    )
                    else -> result.notImplemented()
                }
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
    private val context: Context,
    viewId: Int,
    args: Any?,
    messenger: BinaryMessenger
) : PlatformView {
    // The renderer process can be killed by the system; a dead WebView cannot be reused, so it lives
    // inside a container and is swapped for a fresh instance.
    private val container = FrameLayout(context)
    private var webView: WebView = createWebView()
    private val channel = MethodChannel(messenger, "cn.campusatlas/scene_webview_$viewId")
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var disposed = false

    // The loopback asset server picks a random port; every page must stay on the pinned one.
    // Only Dart (loadUrl) may move the pin, e.g. after the asset server restarts on a new port (same as iOS).
    private var pinnedPort: Int = -1
    private var lastSceneUrl: String? = null
    private var renderRecreations = 0
    private val maxRenderRecreations = 3
    private var readyToken = 0
    private val sceneStableMs = 30_000L

    private fun loopbackPort(rawUrl: String?): Int = try {
        java.net.URI(rawUrl).port
    } catch (_: Exception) {
        -1
    }

    private fun isAllowedLoopbackUrl(rawUrl: String?, ignorePin: Boolean = false): Boolean {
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
                (ignorePin || pinnedPort == -1 || port == pinnedPort)
        } catch (_: Exception) {
            false
        }
    }

    /// Only the scene page itself may talk to Flutter, not other documents on the same server.
    private fun isScenePage(rawUrl: String?, ignorePin: Boolean = false): Boolean =
        isAllowedLoopbackUrl(rawUrl, ignorePin) && android.net.Uri.parse(rawUrl).path == "/scene.html"

    // 页面加载完不代表场景能稳定运行：收到 ready 且持续一段时间没再崩溃，才清零渲染进程重建计数
    private fun forwardEvent(msg: String) {
        val isReady = try { org.json.JSONObject(msg).optString("kind") == "ready" } catch (_: Exception) { false }
        if (isReady) {
            val token = ++readyToken
            mainHandler.postDelayed({ if (!disposed && token == readyToken) renderRecreations = 0 }, sceneStableMs)
        }
        channel.invokeMethod("onEvent", msg)
    }

    private fun reportLoadError(reason: String) {
        if (!disposed) channel.invokeMethod("onLoadError", reason)
    }

    private fun loadPinned(url: String) {
        pinnedPort = loopbackPort(url)
        lastSceneUrl = url
        installBridge(webView)
        webView.loadUrl(url)
    }

    /// 只接受场景页主框架、且来源为钉定端口的消息。
    private fun installBridge(view: WebView) {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) return
        val origin = "http://127.0.0.1:$pinnedPort"
        WebViewCompat.removeWebMessageListener(view, "CampusBridge")
        WebViewCompat.addWebMessageListener(view, "CampusBridge", setOf(origin)) { source, message, sourceOrigin, isMainFrame, _ ->
            val msg = message.data
            if (!disposed &&
                source === webView &&
                isMainFrame &&
                sourceOrigin.toString() == origin &&
                isScenePage(source.url) &&
                msg != null
            ) {
                forwardEvent(msg)
            }
        }
    }

    private fun createWebView(): WebView {
        val view = WebView(context)
        view.setBackgroundColor(Color.TRANSPARENT)
        view.isVerticalScrollBarEnabled = false
        view.isHorizontalScrollBarEnabled = false
        view.overScrollMode = View.OVER_SCROLL_NEVER
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                if (request?.isForMainFrame != true) return true
                return !isScenePage(request.url?.toString())
            }

            override fun onRenderProcessGone(view: WebView?, detail: RenderProcessGoneDetail?): Boolean {
                if (disposed || view !== webView) return true
                if (renderRecreations >= maxRenderRecreations) {
                    reportLoadError("render process gone repeatedly")
                    return true
                }
                // 渲染进程反复死亡时逐次退避（1s、2s、4s），超过上限交给 Dart 显示重试
                val delayMs = 1000L shl renderRecreations
                renderRecreations += 1
                readyToken += 1
                mainHandler.postDelayed({ if (!disposed) recreateWebView() }, delayMs)
                return true
            }

            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
                if (disposed || view !== webView || request?.isForMainFrame != true) return
                reportLoadError(error?.description?.toString() ?: "load failed")
            }

            override fun onReceivedHttpError(view: WebView?, request: WebResourceRequest?, errorResponse: WebResourceResponse?) {
                if (disposed || view !== webView || request?.isForMainFrame != true) return
                reportLoadError("http ${errorResponse?.statusCode ?: 0}")
            }
        }
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            cacheMode = WebSettings.LOAD_NO_CACHE
            mediaPlaybackRequiresUserGesture = false
        }
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            // 旧版 WebView 没有 WebMessageListener，JavascriptInterface 无法区分调用框架；
            // scene.html 的 CSP 为 frame-src 'none'，页面内不会出现子框架。
            view.addJavascriptInterface(object {
                @JavascriptInterface
                fun postMessage(msg: String) {
                    mainHandler.post {
                        if (!disposed && view === webView && isScenePage(view.url)) {
                            forwardEvent(msg)
                        }
                    }
                }
            }, "CampusBridge")
        }
        container.addView(
            view,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        )
        return view
    }

    private fun recreateWebView() {
        val dead = webView
        container.removeView(dead)
        dead.removeJavascriptInterface("CampusBridge")
        dead.destroy()
        webView = createWebView()
        // The reloaded page posts 'ready' again, which makes Dart resend the full config.
        lastSceneUrl?.let { loadPinned(it) }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            if (disposed) {
                result.error("disposed", "scene view already disposed", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "loadUrl" -> {
                    val url = call.arguments as? String
                    if (isScenePage(url, ignorePin = true)) {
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
                            "(function(){if(!window.receiveCampusConfig)return false;window.receiveCampusConfig(($wrapped)[0]);return true;})()"
                        ) { applied ->
                            when {
                                disposed -> result.error("disposed", "scene view already disposed", null)
                                applied == "true" -> result.success(null)
                                else -> result.error("not_ready", "scene page has not finished loading", null)
                            }
                        }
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

    override fun getView(): View = container

    override fun dispose() {
        disposed = true
        mainHandler.removeCallbacksAndMessages(null)
        channel.setMethodCallHandler(null)
        webView.stopLoading()
        webView.removeJavascriptInterface("CampusBridge")
        container.removeView(webView)
        webView.destroy()
    }
}
