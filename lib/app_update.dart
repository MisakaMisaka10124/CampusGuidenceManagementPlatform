/// App 启动版本检查与 GitHub Release 下载地址构造（§1）。
///
/// 安全边界：
/// - 正式包更新推送仅接受 `X.Y.Z` 三段纯数字语义化版本号，拒绝 `-beta.1` 等预发布后缀；
/// - Android 安装包下载地址只将校验通过的版本号拼入固定 GitHub Release 模板，绝不接受任意外部 URL。
const String githubReleaseDownloadBase =
    'https://github.com/MisakaMisaka10124/CampusGuidenceManagementPlatform/releases/download';

final RegExp _formalSemVerPattern = RegExp(r'^([0-9]{1,5})\.([0-9]{1,5})\.([0-9]{1,5})$');
final RegExp _runtimeSemVerPattern = RegExp(
  r'^([0-9]{1,5})\.([0-9]{1,5})\.([0-9]{1,5})(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$',
);

bool _hasLeadingZero(String seg) => seg.length > 1 && seg.startsWith('0');

/// 校验并规范化服务端下发的正式发布版本号（允许可选 `v` 前缀，拒绝预发布后缀与构建元数据）。
String? normalizeFormalReleaseVersion(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
  final m = _formalSemVerPattern.firstMatch(s);
  if (m == null) return null;
  final g1 = m.group(1)!;
  final g2 = m.group(2)!;
  final g3 = m.group(3)!;
  if (_hasLeadingZero(g1) || _hasLeadingZero(g2) || _hasLeadingZero(g3)) {
    return null;
  }
  return '${int.parse(g1)}.${int.parse(g2)}.${int.parse(g3)}';
}

/// 解析客户端本地运行版本号（兼容 `1.2.1+121` 或测试包 `1.2.1-beta.1`）。
({int major, int minor, int patch, String pre})? parseAppSemVer(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('v') || s.startsWith('V')) s = s.substring(1);
  final m = _runtimeSemVerPattern.firstMatch(s);
  if (m == null) return null;
  final g1 = m.group(1)!;
  final g2 = m.group(2)!;
  final g3 = m.group(3)!;
  if (_hasLeadingZero(g1) || _hasLeadingZero(g2) || _hasLeadingZero(g3)) {
    return null;
  }
  return (
    major: int.parse(g1),
    minor: int.parse(g2),
    patch: int.parse(g3),
    pre: m.group(4) ?? '',
  );
}

/// 按语义化版本逐段比较数字：`< 0` 表示 [currentVersion] 低于 [targetVersion]。
/// 同主次修订号时，带预发布后缀的本地包低于正式版（例如 `1.2.1-beta.1 < 1.2.1`）。
int? compareAppSemVer(String? currentVersion, String? targetVersion) {
  final a = parseAppSemVer(currentVersion);
  final b = parseAppSemVer(targetVersion);
  if (a == null || b == null) return null;
  if (a.major != b.major) return a.major.compareTo(b.major);
  if (a.minor != b.minor) return a.minor.compareTo(b.minor);
  if (a.patch != b.patch) return a.patch.compareTo(b.patch);
  if (a.pre.isEmpty && b.pre.isEmpty) return 0;
  if (a.pre.isNotEmpty && b.pre.isEmpty) return -1;
  if (a.pre.isEmpty && b.pre.isNotEmpty) return 1;
  return a.pre.compareTo(b.pre);
}

/// 判断本次启动是否需要弹出新版本提示。
bool shouldPromptAppUpdate({
  required String currentVersion,
  required String latestVersion,
  required String ignoredVersion,
  required bool isWeb,
}) {
  if (isWeb) return false;
  final cleanLatest = normalizeFormalReleaseVersion(latestVersion);
  if (cleanLatest == null) return false;
  final cmp = compareAppSemVer(currentVersion, cleanLatest);
  if (cmp == null || cmp >= 0) return false;
  final cleanIgnored = normalizeFormalReleaseVersion(ignoredVersion);
  if (cleanIgnored != null && cleanIgnored == cleanLatest) return false;
  return true;
}

/// 严格按 `.github/workflows/release.yml` 正式版 APK 命名构造固定 GitHub Release 下载链接。
Uri? buildAndroidReleaseApkUri(String? latestVersion) {
  final clean = normalizeFormalReleaseVersion(latestVersion);
  if (clean == null) return null;
  return Uri.parse(
    '$githubReleaseDownloadBase/v$clean/campus-android-$clean-prod-release.apk',
  );
}
