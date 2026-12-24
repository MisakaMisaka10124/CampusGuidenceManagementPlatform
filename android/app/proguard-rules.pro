# Flutter 引擎与插件的 keep 规则由 Flutter Gradle 插件自动注入，这里只保留本工程自身需要的规则。

# 三维场景 WebView 桥：R8 不能移除或重命名 @JavascriptInterface 方法，否则 scene.js 调不到 CampusBridge.postMessage。
# （新版 WebView 走 androidx.webkit WebMessageListener，库自带 keep 规则；此条保留给旧版 WebView 的回退路径。）
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}

# 原生平台视图通过 Flutter 注册表按类实例化。
-keep class cn.campusatlas.campus_atlas.MainActivity { *; }
-keep class cn.campusatlas.campus_atlas.AndroidSceneWebView { *; }
-keep class cn.campusatlas.campus_atlas.AndroidSceneWebViewFactory { *; }
