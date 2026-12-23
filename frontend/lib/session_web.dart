import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;

/// Explicitly enables `withCredentials = true` so persistent HttpOnly cookies
/// (`campus.session` / `campus.cid`) work seamlessly across both same-origin
/// and external reverse-proxied / cross-origin Web deployments (F-41).
http.Client sessionClient() => BrowserClient()..withCredentials = true;

String defaultPlatformApiOrigin(String env) => Uri.base.origin;

Future<bool> hasStoredSessionCookie() async => false;

Future<void> clearStoredSession() async {}
