import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

const String _pendingLogoutKey = 'campus_pending_logout';

/// Explicitly enables `withCredentials = true` so persistent HttpOnly cookies
/// (`campus.session` / `campus.cid`) work seamlessly across both same-origin
/// and external reverse-proxied / cross-origin Web deployments (F-41).
/// The browser itself scopes cookies to the issuing origin.
http.Client sessionClient({bool Function(Uri target)? isTrustedOrigin}) =>
    BrowserClient()..withCredentials = true;

String defaultPlatformApiOrigin(String env) => Uri.base.origin;

Future<bool> hasStoredSessionCookie() async => false;

Future<void> clearStoredSession() async {}

/// The HttpOnly session cookie cannot be removed from script, so an offline logout is
/// remembered here and replayed against the server before the next state fetch.
void markPendingServerLogout() {
  try {
    web.window.localStorage.setItem(_pendingLogoutKey, '1');
  } catch (_) {}
}

Future<void> ensurePendingLogoutLoaded() async {}

bool hasPendingServerLogout() {
  try {
    return web.window.localStorage.getItem(_pendingLogoutKey) == '1';
  } catch (_) {
    return false;
  }
}

void clearPendingServerLogout() {
  try {
    web.window.localStorage.removeItem(_pendingLogoutKey);
  } catch (_) {}
}

bool sessionPersistenceFailed() => false;

/// 同源各窗口共用 Cookie 罐：登录与待吊销登出各写带时间戳的标记互相避让。
/// 每个请求一个 `key:token` 独立键，只清自己的；重复写入即续期，超过 maxAge 视为残留。
void setCrossWindowMark(String key, String token) {
  try {
    web.window.localStorage.setItem('$key:$token', DateTime.now().millisecondsSinceEpoch.toString());
  } catch (_) {}
}

void clearCrossWindowMark(String key, String token) {
  try {
    web.window.localStorage.removeItem('$key:$token');
  } catch (_) {}
}

bool crossWindowMarkFresh(String key, Duration maxAge) {
  try {
    final storage = web.window.localStorage;
    final now = DateTime.now().millisecondsSinceEpoch;
    final stale = <String>[];
    var fresh = false;
    for (var i = 0; i < storage.length; i++) {
      final k = storage.key(i);
      if (k == null || !k.startsWith('$key:')) continue;
      final at = int.tryParse(storage.getItem(k) ?? '');
      final age = at == null ? -1 : now - at;
      if (age >= 0 && age < maxAge.inMilliseconds) {
        fresh = true;
      } else {
        stale.add(k);
      }
    }
    for (final k in stale) {
      storage.removeItem(k);
    }
    return fresh;
  } catch (_) {
    return false;
  }
}
