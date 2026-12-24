import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel, appFlavor;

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
    } catch (_) {
      return;
    }
    if (nativeEnv != null && nativeEnv.isNotEmpty && nativeEnv != env) {
      throw StateError(
        '原生包环境为 $nativeEnv，但 Dart 环境为 $env；请用 build 脚本或 --dart-define-from-file=config/$nativeEnv.json 构建',
      );
    }
  }
}
