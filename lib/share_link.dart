/// 分享链接的生成与扫码结果解析，纯 Dart，网页与原生共用。
library;

const Set<String> shareKinds = {'building', 'room', 'route'};

/// 生成 `https://域名/子路径/?share=…` 这种带路径的完整网址：
/// 没有路径时手机相机会把它当成普通文字而不是可点开的链接。
String composeShareUrl(Uri base, Map<String, String> params) {
  var path = base.path;
  if (!path.endsWith('/')) path = '$path/';
  return Uri(
    scheme: base.scheme,
    host: base.host,
    port: base.hasPort ? base.port : null,
    path: path,
    queryParameters: params,
  ).toString();
}

enum ScanKind { share, url, text }

class ScanResult {
  final ScanKind kind;
  final String raw;
  final Map<String, String> params;
  const ScanResult(this.kind, this.raw, [this.params = const {}]);
}

/// [trustedOrigins] 为本平台的地址（后端地址、网页当前地址），只有这些主机上带
/// `share` 参数的链接才在 App 内打开，其余网址交给用户自己决定。
ScanResult classifyScan(String text, Iterable<String> trustedOrigins) {
  final raw = text.trim();
  final uri = Uri.tryParse(raw);
  final isWeb = uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
  if (!isWeb) return ScanResult(ScanKind.text, raw);
  final hosts = <String>{
    for (final o in trustedOrigins)
      if (Uri.tryParse(o.trim()) case final t? when t.host.isNotEmpty)
        t.host.toLowerCase(),
  };
  final kind = uri.queryParameters['share'] ?? '';
  if (hosts.contains(uri.host.toLowerCase()) && shareKinds.contains(kind)) {
    return ScanResult(ScanKind.share, raw, Map.of(uri.queryParameters));
  }
  return ScanResult(ScanKind.url, raw);
}
