import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.latestVersion,
    required this.currentVersion,
    required this.releaseUrl,
    required this.assetName,
    required this.downloadUrl,
    required this.notes,
  });

  final String latestVersion;
  final String currentVersion;
  final String releaseUrl;
  final String assetName;
  final String downloadUrl;
  final String notes;
}

class AppUpdater {
  const AppUpdater._();

  static const _repo = 'cpm2608/anchor';
  static const _apiUrl = 'https://api.github.com/repos/$_repo/releases/latest';
  static const _channel = MethodChannel('com.zhfahim.anchor/fork_bridge');

  static Future<AppUpdateInfo?> checkForUpdate() async {
    try {
      final pkg = await PackageInfo.fromPlatform();
      final current = _normalizeVersion(pkg.version);

      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          headers: const {'Accept': 'application/vnd.github+json'},
        ),
      );
      final response = await dio.get<Map<String, dynamic>>(_apiUrl);
      final data = response.data;
      if (data == null) return null;

      final tag = data['tag_name'] as String?;
      if (tag == null || tag.isEmpty) return null;
      final latest = _normalizeVersion(tag);
      if (!_isNewer(latest, current)) return null;

      final assets = (data['assets'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      final asset = _pickAssetForPlatform(assets);
      if (asset == null) return null;

      final name = asset['name'] as String?;
      final downloadUrl = asset['browser_download_url'] as String?;
      if (name == null || downloadUrl == null) return null;

      return AppUpdateInfo(
        latestVersion: latest,
        currentVersion: current,
        releaseUrl:
            (data['html_url'] as String?) ??
            'https://github.com/$_repo/releases/latest',
        assetName: name,
        downloadUrl: downloadUrl,
        notes: ((data['body'] as String?) ?? '').trim(),
      );
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic>? _pickAssetForPlatform(
    List<Map<String, dynamic>> assets,
  ) {
    bool endsWith(Map<String, dynamic> a, String suffix) {
      final name = (a['name'] as String? ?? '').toLowerCase();
      return name.endsWith(suffix);
    }

    if (Platform.isWindows) {
      for (final a in assets) {
        if (endsWith(a, '-windows-x64-setup.exe')) return a;
      }
      for (final a in assets) {
        if (endsWith(a, '.exe')) return a;
      }
      return null;
    }

    if (Platform.isAndroid) {
      for (final a in assets) {
        if (endsWith(a, '.apk')) return a;
      }
      return null;
    }

    if (Platform.isLinux) {
      if (_isFlatpak()) {
        for (final a in assets) {
          if (endsWith(a, '.flatpak')) return a;
        }
      }
      final preferRpm = _isRpmDistro();
      final primary = preferRpm ? '.rpm' : '.deb';
      final fallback = preferRpm ? '.deb' : '.rpm';
      for (final a in assets) {
        if (endsWith(a, primary)) return a;
      }
      for (final a in assets) {
        if (endsWith(a, fallback)) return a;
      }
      return null;
    }

    return null;
  }

  static bool _isFlatpak() {
    if (Platform.environment.containsKey('FLATPAK_ID')) return true;
    try {
      return File('/.flatpak-info').existsSync();
    } catch (_) {
      return false;
    }
  }

  static bool _isRpmDistro() {
    try {
      final file = File('/etc/os-release');
      if (!file.existsSync()) return false;
      final text = file.readAsStringSync().toLowerCase();
      for (final id in const [
        'fedora',
        'rhel',
        'centos',
        'rocky',
        'almalinux',
        'opensuse',
        'suse',
        'nobara',
        'bazzite',
      ]) {
        if (text.contains(id)) return true;
      }
    } catch (_) {
      // Default to .deb on error.
    }
    return false;
  }

  static String _normalizeVersion(String raw) {
    var v = raw.trim();
    if (v.startsWith('v') || v.startsWith('V')) v = v.substring(1);
    final plus = v.indexOf('+');
    if (plus != -1) v = v.substring(0, plus);
    return v;
  }

  static bool _isNewer(String latest, String current) {
    List<int> parts(String v) => v
        .split('-')
        .first
        .split('.')
        .map((p) => int.tryParse(p) ?? 0)
        .toList();
    final a = parts(latest);
    final b = parts(current);
    final len = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < len; i++) {
      final av = i < a.length ? a[i] : 0;
      final bv = i < b.length ? b[i] : 0;
      if (av != bv) return av > bv;
    }
    return false;
  }

  static Future<void> _downloadAndInstall(
    AppUpdateInfo info,
    void Function(double progress, String status) onProgress,
  ) async {
    final baseDir = await getTemporaryDirectory();
    final updatesDir = Directory(
      '${baseDir.path}${Platform.pathSeparator}updates',
    );
    if (!await updatesDir.exists()) {
      await updatesDir.create(recursive: true);
    }
    final target = File(
      '${updatesDir.path}${Platform.pathSeparator}${info.assetName}',
    );
    if (await target.exists()) {
      await target.delete();
    }

    onProgress(0, 'Descargando ${info.assetName}...');
    await Dio().download(
      info.downloadUrl,
      target.path,
      onReceiveProgress: (received, total) {
        if (total > 0) {
          final pct = received / total;
          onProgress(
            pct,
            'Descargando... ${(pct * 100).toStringAsFixed(0)}%',
          );
        }
      },
    );

    onProgress(1, 'Iniciando instalador...');

    if (Platform.isWindows) {
      await Process.start(
        target.path,
        ['/SILENT'],
        mode: ProcessStartMode.detached,
      );
      exit(0);
    }

    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('installApk', {'path': target.path});
      return;
    }

    if (Platform.isLinux) {
      if (target.path.toLowerCase().endsWith('.flatpak')) {
        try {
          final result = await Process.run(
            'flatpak-spawn',
            ['--host', 'flatpak', 'install', '--user', '-y', '--reinstall', target.path],
          );
          if (result.exitCode != 0) {
            await Process.start(
              'flatpak-spawn',
              ['--host', 'xdg-open', target.path],
              mode: ProcessStartMode.detached,
            );
          }
        } catch (_) {
          await launchUrl(
            Uri.file(target.path),
            mode: LaunchMode.externalApplication,
          );
        }
        return;
      }
      final isRpm = target.path.toLowerCase().endsWith('.rpm');
      try {
        final cmd = isRpm ? 'dnf' : 'apt';
        final result = await Process.run(
          'pkexec',
          [cmd, 'install', '-y', target.path],
        );
        if (result.exitCode != 0) {
          await Process.start(
            'xdg-open',
            [target.path],
            mode: ProcessStartMode.detached,
          );
        }
      } catch (_) {
        await launchUrl(
          Uri.file(target.path),
          mode: LaunchMode.externalApplication,
        );
      }
    }
  }
}

/// Overlay widget placed inside MaterialApp.router's builder so it can display
/// update prompts anywhere (including the login screen) without needing a
/// Navigator context.
class AppUpdateHost extends StatefulWidget {
  const AppUpdateHost({super.key});

  @override
  State<AppUpdateHost> createState() => _AppUpdateHostState();
}

class _AppUpdateHostState extends State<AppUpdateHost> {
  AppUpdateInfo? _info;
  bool _dismissed = false;
  bool _busy = false;
  double _progress = 0;
  String? _status;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 3), () async {
      final info = await AppUpdater.checkForUpdate();
      if (!mounted || info == null) return;
      setState(() => _info = info);
    });
  }

  Future<void> _startUpdate() async {
    final info = _info;
    if (info == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = 0;
      _status = 'Preparando descarga...';
    });
    try {
      await AppUpdater._downloadAndInstall(
        info,
        (progress, status) {
          if (!mounted) return;
          setState(() {
            _progress = progress;
            _status = status;
          });
        },
      );
      if (mounted) setState(() => _dismissed = true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'No se pudo instalar la actualización: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    if (info == null || _dismissed) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Material(
              elevation: 8,
              borderRadius: BorderRadius.circular(16),
              color: theme.colorScheme.surfaceContainerHigh,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Actualización disponible (v${info.latestVersion})',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Versión actual: v${info.currentVersion} → v${info.latestVersion}\n'
                      'Paquete: ${info.assetName}',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (_busy) ...[
                      const SizedBox(height: 12),
                      LinearProgressIndicator(
                        value: _progress > 0 ? _progress : null,
                      ),
                      if (_status != null) ...[
                        const SizedBox(height: 6),
                        Text(_status!, style: theme.textTheme.bodySmall),
                      ],
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() => _dismissed = true),
                          child: const Text('Más tarde'),
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => launchUrl(
                                    Uri.parse(info.releaseUrl),
                                    mode: LaunchMode.externalApplication,
                                  ),
                          child: const Text('Ver release'),
                        ),
                        FilledButton(
                          onPressed: _busy ? null : _startUpdate,
                          child: const Text('Actualizar ahora'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
