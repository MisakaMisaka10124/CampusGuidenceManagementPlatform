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

    private fun isAllowedLoopbackUrl(rawUrl: String?): Boolean {
        if (rawUrl.isNullOrEmpty()) return false
        return rawUrl.startsWith("http://127.0.0.1:")
    }

    init {
        webView.setBackgroundColor(Color.TRANSPARENT)
        webView.isVerticalScrollBarEnabled = false
        webView.isHorizontalScrollBarEnabled = false
        webView.overScrollMode = View.OVER_SCROLL_NEVER
        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                val target = request?.url?.toString()
                return !isAllowedLoopbackUrl(target)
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
                    if (isAllowedLoopbackUrl(webView.url)) {
                        channel.invokeMethod("onEvent", msg)
                    }
                }
            }
        }, "CampusBridge")

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "loadUrl" -> {
                    val url = call.arguments as? String
                    if (isAllowedLoopbackUrl(url)) webView.loadUrl(url!!)
                    result.success(null)
                }
                "sendConfig" -> {
                    val jsonStr = call.arguments as? String
                    if (!jsonStr.isNullOrEmpty() && isAllowedLoopbackUrl(webView.url)) {
                        val wrapped = JSONArray().put(jsonStr).toString()
                        webView.evaluateJavascript(
                            "if(window.receiveCampusConfig){window.receiveCampusConfig(($wrapped)[0]);}",
                            null
                        )
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        val params = args as? Map<*, *>
        val initialUrl = params?.get("url") as? String
        if (isAllowedLoopbackUrl(initialUrl)) {
            webView.loadUrl(initialUrl!!)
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
