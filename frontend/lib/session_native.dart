import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'api_config.dart';

const String _sessionStorageKey = 'campus_atlas_session_cookie_v2';

const FlutterSecureStorage _secureStorage = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);

MobileSession? _activeMobileSession;

String defaultPlatformApiOrigin(String env) {
  if (env == 'prod' || env == 'staging') {
    throw StateError(
      '原生生产/预发构建必须通过 --dart-define=CAMPUS_API=https://你的服务域名 显式配置后端地址',
    );
  }
  return ApiHost.devOrigin(android: Platform.isAndroid);
}

/// Returns the platform-private application support directory (never falls back to world-readable /tmp).
Future<Directory?> resolveCampusAppSupportDir() async {
  try {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}campus_atlas');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  } catch (_) {
    return null;
  }
}

/// Best-effort cleanup of legacy plaintext session cookie files from earlier versions (F-45).
Future<void> _purgeLegacyPlaintextCookies() async {
  final legacyCandidates = <String>[
    if (Platform.environment['HOME'] case final h? when h.isNotEmpty)
      Platform.isIOS
          ? '$h/Documents/.campus_atlas/campus_atlas_session.cookie'
          : '$h/.campus_atlas/campus_atlas_session.cookie',
    if (Platform.environment['APPDATA'] case final a? when a.isNotEmpty)
      '$a/CampusAtlas/campus_atlas_session.cookie',
    if (Platform.environment['XDG_DATA_HOME'] case final x? when x.isNotEmpty)
      '$x/campus_atlas/campus_atlas_session.cookie',
    '${Directory.systemTemp.path}${Platform.pathSeparator}campus_atlas_session.cookie',
  ];
  for (final path in legacyCandidates) {
    try {
      final f = File(path);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }
}

Future<bool> hasStoredSessionCookie() async {
  try {
    final active = _activeMobileSession;
    if (active != null) {
      await active.ensureLoaded();
      return active.hasSessionCookie;
    }
    final saved = (await _secureStorage.read(key: _sessionStorageKey))?.trim();
    return saved != null && saved.contains('campus.session=');
  } catch (_) {
    return false;
  }
}

Future<void> clearStoredSession() async {
  _activeMobileSession?.clearMemory();
  try {
    await _secureStorage.delete(key: _sessionStorageKey);
  } catch (_) {}
}

/// Native sessions are cleared from secure storage directly, so no server replay is needed.
void markPendingServerLogout() {}

bool hasPendingServerLogout() => false;

void clearPendingServerLogout() {}

/// True when the last attempt to write the session into secure storage failed, meaning the
/// login only lives in memory and will be lost when the app restarts.
bool sessionPersistenceFailed() => _activeMobileSession?._persistFailed ?? false;

class MobileSession extends http.BaseClient {
  final http.Client inner = http.Client();
  final bool Function(Uri target)? isTrustedOrigin;
  String? _session;
  Future<void>? _loadFuture;
  Future<void> _writeChain = Future<void>.value();
  int _generation = 0;
  bool _persistFailed = false;

  MobileSession({this.isTrustedOrigin}) {
    _activeMobileSession = this;
  }

  bool get hasSessionCookie =>
      _session != null && _session!.contains('campus.session=');

  /// Responses to requests issued before this call can no longer revive the cleared session.
  void clearMemory() {
    _generation++;
    _session = null;
    _persistFailed = false;
  }

  Future<void> ensureLoaded() {
    return _loadFuture ??= _loadFromSecureStorage();
  }

  Future<void> _loadFromSecureStorage() async {
    final generation = _generation;
    try {
      final saved = (await _secureStorage.read(key: _sessionStorageKey))?.trim();
      if (generation == _generation &&
          saved != null &&
          saved.isNotEmpty &&
          !saved.endsWith('=')) {
        _session = saved;
      }
    } catch (_) {
      _session = null;
    }
    // Remove any legacy plaintext cookie file once secure storage is active
    await _purgeLegacyPlaintextCookies();
  }

  Future<void> _persist(String? value) {
    _session = value;
    final generation = _generation;
    _writeChain = _writeChain.then((_) async {
      if (generation != _generation) return;
      try {
        if (value == null || value.isEmpty) {
          await _secureStorage.delete(key: _sessionStorageKey);
        } else {
          await _secureStorage.write(key: _sessionStorageKey, value: value);
        }
        _persistFailed = false;
      } catch (_) {
        _persistFailed = value != null && value.isNotEmpty;
      }
    });
    return _writeChain;
  }

  static bool _isExpiredSetCookie(String headerSegment, String value) {
    if (value.isEmpty) return true;
    final lower = headerSegment.toLowerCase();
    if (lower.contains('1970')) return true;
    if (RegExp(r'max-age\s*=\s*0(?:\s*;|$)').hasMatch(lower)) return true;
    return false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await ensureLoaded();
    final trusted = isTrustedOrigin?.call(request.url) ?? false;
    final generation = _generation;
    if (trusted && _session != null && _session!.isNotEmpty) {
      request.headers['Cookie'] = _session!;
    }
    final response = await inner.send(request);
    final rawSetCookie = response.headers['set-cookie'];
    if (trusted &&
        generation == _generation &&
        rawSetCookie != null &&
        rawSetCookie.isNotEmpty) {
      // Preserve campus.session and campus.cid cookies across native HTTP requests
      final cookies = <String, String>{};
      if (_session != null && _session!.isNotEmpty) {
        for (final part in _session!.split(';')) {
          final kv = part.trim();
          final eq = kv.indexOf('=');
          if (eq > 0) {
            cookies[kv.substring(0, eq).trim()] = kv.substring(eq + 1).trim();
          }
        }
      }
      for (final headerSegment in rawSetCookie.split(
        RegExp(r',(?=\s*[A-Za-z0-9_.-]+=)'),
      )) {
        final pair = headerSegment.split(';').first.trim();
        final eqIdx = pair.indexOf('=');
        if (eqIdx <= 0) continue;
        final k = pair.substring(0, eqIdx).trim();
        final v = pair.substring(eqIdx + 1).trim();
        if (_isExpiredSetCookie(headerSegment, v)) {
          cookies.remove(k);
        } else {
          cookies[k] = v;
        }
      }
      if (cookies.isEmpty) {
        await _persist(null);
      } else {
        await _persist(
          cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
        );
      }
    }
    return response;
  }

  @override
  void close() {
    if (identical(_activeMobileSession, this)) {
      _activeMobileSession = null;
    }
    inner.close();
  }
}

http.Client sessionClient({bool Function(Uri target)? isTrustedOrigin}) =>
    MobileSession(isTrustedOrigin: isTrustedOrigin);
