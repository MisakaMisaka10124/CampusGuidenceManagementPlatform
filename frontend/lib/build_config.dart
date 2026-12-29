import 'package:flutter/foundation.dart' show kIsWeb, kReleaseMode;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, appFlavor;

/// Compile-time build configuration controlled via `--dart-define` or `--dart-define-from-file`.
class BuildConfig {
  static const String _explicitEnv = String.fromEnvironment('CAMPUS_ENV');

  /// Build environment flavor: `dev` | `staging` | `prod`. Falls back to the `--flavor` the
  /// package was built with, so a prod/staging flavor can never silently run as dev.
  static const String env = _explicitEnv != ''
      ? _explicitEnv
      : (appFlavor ?? 'dev');

  /// Display title per build variant.
  static const String appName = String.fromEnvironment(
    'CAMPUS_APP_NAME',
    defaultValue: '校园数字孪生管理系统',
  );

  /// Verbose network/diagnostic logging flag (enabled in dev/staging by default).
  static const bool enableLog = bool.fromEnvironment(
    'CAMPUS_ENABLE_LOG',
    defaultValue: env != 'prod',
  );

  /// Compile-time fallback app version (aligned with pubspec.yaml; overridden by native package info when available).
  static const String compiledAppVersion = String.fromEnvironment(
    'CAMPUS_APP_VERSION',
    defaultValue: '1.2.5',
  );

  static String _runtimeAppVersion = compiledAppVersion;

  static String get appVersion => _runtimeAppVersion;

  static bool get isProd => env == 'prod';
  static bool get isStaging => env == 'staging';
  static bool get isDev => env == 'dev';

  static const MethodChannel _buildChannel = MethodChannel(
    'cn.campusatlas/build',
  );

  /// Refuses to start when the Dart environment disagrees with the native package identity
  /// (`--flavor` on Android, the xcconfig-selected Bundle ID on iOS, e.g. an Xcode Release run
  /// without dart-defines), instead of shipping a prod identity that talks to a dev backend.
  static Future<void> verifyNativeBuildEnv() async {
    if (_explicitEnv != '' && appFlavor != null && _explicitEnv != appFlavor) {
      throw StateError(
        'CAMPUS_ENV=$_explicitEnv 与构建 flavor=$appFlavor 不一致，请检查构建参数',
      );
    }
    if (kIsWeb) return;
    String? nativeEnv;
    try {
      nativeEnv = await _buildChannel.invokeMethod<String>('buildEnv');
    } on MissingPluginException {
      // 没有原生实现的平台（桌面、测试）无从校验
      return;
    } catch (_) {
      // 原生端存在却读取失败：发布包不能带着未验证的身份继续运行
      if (kReleaseMode) rethrow;
      return;
    }
    if (nativeEnv != null && nativeEnv.isNotEmpty && nativeEnv != env) {
      throw StateError(
        '原生包环境为 $nativeEnv，但 Dart 环境为 $env；请用 build 脚本或 --dart-define-from-file=config/$nativeEnv.json 构建',
      );
    }
    try {
      final ver = await _buildChannel.invokeMethod<String>('appVersion');
      if (ver != null && ver.trim().isNotEmpty) {
        _runtimeAppVersion = ver.trim();
      }
    } catch (_) {
      // 兼容尚未提供 appVersion 方法的原生壳或测试运行器，平滑回退至编译期版本号
    }
  }
}
