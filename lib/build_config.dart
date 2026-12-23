/// Compile-time build configuration controlled via `--dart-define` or `--dart-define-from-file`.
class BuildConfig {
  /// Build environment flavor: `dev` | `staging` | `prod`
  static const String env = String.fromEnvironment(
    'CAMPUS_ENV',
    defaultValue: 'dev',
  );

  /// Display title per build variant.
  static const String appName = String.fromEnvironment(
    'CAMPUS_APP_NAME',
    defaultValue: '校园图景',
  );

  /// Verbose network/diagnostic logging flag (enabled in dev/staging by default).
  static const bool enableLog = bool.fromEnvironment(
    'CAMPUS_ENABLE_LOG',
    defaultValue: env != 'prod',
  );

  static bool get isProd => env == 'prod';
  static bool get isStaging => env == 'staging';
  static bool get isDev => env == 'dev';
}
