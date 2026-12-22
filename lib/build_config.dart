/// Compile-time build configuration controlled via `--dart-define` or `--dart-define-from-file`.
class BuildConfig {
  /// Build environment flavor: `dev` | `staging` | `prod`
  static const String env = String.fromEnvironment(
    'CAMPUS_ENV',
    defaultValue: 'dev',
  );

  /// Explicit backend API origin (empty on Web means same-origin `Uri.base.origin`).
  static const String apiOrigin = String.fromEnvironment('CAMPUS_API');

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
