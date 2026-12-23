import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Returns a persistent file-backed storage wrapper on Linux/Windows so
/// `server_url` and auth tokens never vanish when the OS keyring is locked or
/// unavailable (e.g. across restarts or Wayland/autologin sessions).
///
/// On Android, iOS, and macOS it returns the standard [FlutterSecureStorage].
FlutterSecureStorage createAppSecureStorage() {
  if (Platform.isLinux || Platform.isWindows) {
    return DesktopPersistentStorage();
  }
  return const FlutterSecureStorage();
}

class DesktopPersistentStorage extends FlutterSecureStorage {
  DesktopPersistentStorage() : super();

  Map<String, String>? _cache;

  static File _storageFile() {
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'] ??
          Platform.environment['USERPROFILE'] ??
          Directory.systemTemp.path;
      return File('$appData\\anchor\\storage.json');
    }
    final xdg = Platform.environment['XDG_CONFIG_HOME'];
    final home = Platform.environment['HOME'] ?? '/tmp';
    final base = (xdg != null && xdg.isNotEmpty) ? xdg : '$home/.config';
    return File('$base/anchor/storage.json');
  }

  Map<String, String> _loadSync() {
    if (_cache != null) return _cache!;
    final file = _storageFile();
    final map = <String, String>{};
    try {
      if (file.existsSync()) {
        final raw = file.readAsStringSync();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            for (final entry in decoded.entries) {
              if (entry.key is String && entry.value is String) {
                map[entry.key as String] = entry.value as String;
              }
            }
          }
        }
      }
    } catch (_) {
      // Ignore corrupt file and start fresh.
    }
    _cache = map;
    return map;
  }

  Future<void> _save(Map<String, String> map) async {
    final file = _storageFile();
    final dir = file.parent;
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(map), flush: true);
    await tmp.rename(file.path);
    if (Platform.isLinux) {
      try {
        await Process.run('chmod', ['600', file.path]);
      } catch (_) {
        // Best-effort permission hardening.
      }
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final map = _loadSync();
    if (map.containsKey(key)) return map[key];
    // Best-effort migration from existing OS keyring entry.
    try {
      final legacy = await super.read(
        key: key,
        iOptions: iOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );
      if (legacy != null) {
        map[key] = legacy;
        await _save(map);
        return legacy;
      }
    } catch (_) {
      // Keyring locked or unavailable.
    }
    return null;
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final map = _loadSync();
    if (value == null) {
      map.remove(key);
    } else {
      map[key] = value;
    }
    await _save(map);
    try {
      await super.write(
        key: key,
        value: value,
        iOptions: iOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );
    } catch (_) {
      // Ignore keyring failures; persistent file already saved.
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final map = _loadSync();
    map.remove(key);
    await _save(map);
    try {
      await super.delete(
        key: key,
        iOptions: iOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );
    } catch (_) {
      // Ignore keyring failures.
    }
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _cache = <String, String>{};
    await _save(_cache!);
    try {
      await super.deleteAll(
        iOptions: iOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      );
    } catch (_) {
      // Ignore keyring failures.
    }
  }

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final value = await read(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
    return value != null;
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return Map<String, String>.from(_loadSync());
  }
}
