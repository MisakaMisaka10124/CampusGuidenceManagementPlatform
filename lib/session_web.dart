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
