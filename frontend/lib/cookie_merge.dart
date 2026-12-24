/// 合并一次响应带回的 Set-Cookie。
///
/// 每个请求发出时分配递增序号 [requestSeq]，[stamps] 记录每个 Cookie 最后由哪个序号的响应写入。
/// 只有比已写入者更晚发出的请求才能改写该 Cookie，并发请求乱序返回时旧会话不会覆盖新会话。
/// [updates] 中值为 null 表示服务端要求删除。
({Map<String, String> cookies, Map<String, int> stamps}) mergeSetCookies({
  required Map<String, String> current,
  required Map<String, int> stamps,
  required int requestSeq,
  required Map<String, String?> updates,
}) {
  final cookies = Map<String, String>.from(current);
  final nextStamps = Map<String, int>.from(stamps);
  updates.forEach((name, value) {
    if ((nextStamps[name] ?? 0) > requestSeq) return;
    nextStamps[name] = requestSeq;
    if (value == null) {
      cookies.remove(name);
    } else {
      cookies[name] = value;
    }
  });
  return (cookies: cookies, stamps: nextStamps);
}
