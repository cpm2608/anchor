import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../domain/auth_failure.dart';

class DesktopOidcResult {
  const DesktopOidcResult({
    required this.code,
    required this.codeVerifier,
    required this.nonce,
    this.iss,
  });

  final String code;
  final String codeVerifier;
  final String nonce;
  final String? iss;
}

/// External-browser OIDC + PKCE (S256) flow for Linux, Windows, and Android.
class DesktopOidc {
  const DesktopOidc._();

  static const _callbackFileName = 'anchor_oidc_callback.url';
  static const _timeout = Duration(minutes: 5);
  static const _pollInterval = Duration(milliseconds: 250);
  static const _channel = MethodChannel('com.zhfahim.anchor/fork_bridge');

  static bool isGoogleEndpoint(String? url) {
    if (url == null || url.isEmpty) return false;
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return host == 'google.com' ||
        host.endsWith('.google.com') ||
        host.contains('accounts.google');
  }

  static Future<String> resolveAuthorizationEndpoint({
    required String issuerUrl,
    String? authorizationEndpoint,
  }) async {
    if (authorizationEndpoint != null && authorizationEndpoint.isNotEmpty) {
      return authorizationEndpoint;
    }
    return _discoverAuthorizationEndpoint(issuerUrl);
  }

  /// True 1-click Google login via the server's own web OIDC endpoint
  /// (`/api/auth/oidc/initiate?redirect=/app-callback`).
  /// Expects the reverse proxy (e.g. Pangolin/Traefik) to redirect
  /// `/login?code=...&redirect=/app-callback` to `anchor://oidc/callback?code=...`.
  static Future<Map<String, dynamic>?> authorizeViaServerWeb(
    String serverUrl,
  ) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      throw const ProviderSignInFailure('No se encontró la URL del servidor.');
    }

    final authUri = Uri.parse(
      '$base/api/auth/oidc/initiate?redirect=%2Fapp-callback',
    );

    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('clearOidcCallback');
    } else {
      final file = _callbackFile();
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException {
          // Ignore stale file removal errors.
        }
      }
    }

    final launched = await launchUrl(
      authUri,
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw const ProviderSignInFailure('No se pudo abrir el navegador externo.');
    }

    final deadline = DateTime.now().add(_timeout);
    while (DateTime.now().isBefore(deadline)) {
      String? raw;
      if (Platform.isAndroid) {
        try {
          raw = await _channel.invokeMethod<String>('takeOidcCallback');
        } catch (_) {
          raw = null;
        }
      } else {
        final file = _callbackFile();
        if (await file.exists()) {
          try {
            raw = (await file.readAsString()).trim();
            await file.delete();
          } on FileSystemException {
            raw = null;
          }
        }
      }

      if (raw != null && raw.isNotEmpty) {
        final callback = Uri.tryParse(raw.trim());
        if (callback == null) {
          throw const ProviderSignInFailure('Respuesta de inicio de sesión inválida.');
        }
        final error = callback.queryParameters['error'];
        if (error != null && error.isNotEmpty) {
          if (error == 'access_denied') return null;
          final desc = callback.queryParameters['error_description']?.trim();
          throw ProviderSignInFailure(
            desc != null && desc.isNotEmpty ? desc : error,
          );
        }
        final code = callback.queryParameters['code'];
        if (code == null || code.isEmpty) return null;

        final dio = Dio(
          BaseOptions(
            baseUrl: base,
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 15),
          ),
        );
        final response = await dio.post<dynamic>(
          '/api/auth/oidc/exchange',
          data: {'code': code},
        );
        final data = response.data;
        if (data is Map<String, dynamic> && data['access_token'] is String) {
          return data;
        }
        throw const ProviderSignInFailure(
          'No se pudo validar el código de inicio de sesión.',
        );
      }

      await Future<void>.delayed(_pollInterval);
    }
    return null;
  }

  static File _callbackFile() {
    final sep = Platform.pathSeparator;
    final dir = Directory.systemTemp.path;
    return File(
      dir.endsWith(sep) ? '$dir$_callbackFileName' : '$dir$sep$_callbackFileName',
    );
  }

  /// Opens the user's default external browser for OIDC login and waits for
  /// `anchor://oidc/callback?...` to be handed back by the OS.
  static Future<DesktopOidcResult?> authorize({
    required String clientId,
    required String redirectUri,
    required String issuerUrl,
    String? authorizationEndpoint,
    List<String> scopes = const ['openid', 'email', 'profile'],
  }) async {
    final authEndpoint = (authorizationEndpoint != null &&
            authorizationEndpoint.isNotEmpty)
        ? authorizationEndpoint
        : await _discoverAuthorizationEndpoint(issuerUrl);

    final codeVerifier = _randomUrlSafe(64);
    final codeChallenge = _base64UrlNoPad(_sha256(utf8.encode(codeVerifier)));
    final state = _randomUrlSafe(32);
    final nonce = _randomUrlSafe(32);

    final baseUri = Uri.parse(authEndpoint);
    final params = <String, String>{
      ...baseUri.queryParameters,
      'response_type': 'code',
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'scope': scopes.join(' '),
      'code_challenge': codeChallenge,
      'code_challenge_method': 'S256',
      'state': state,
      'nonce': nonce,
    };
    final authUri = baseUri.replace(queryParameters: params);

    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('clearOidcCallback');
    } else {
      final file = _callbackFile();
      if (await file.exists()) {
        try {
          await file.delete();
        } on FileSystemException {
          // Ignore stale file removal errors.
        }
      }
    }

    final launched = await launchUrl(
      authUri,
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw const ProviderSignInFailure('No se pudo abrir el navegador externo.');
    }

    final deadline = DateTime.now().add(_timeout);
    while (DateTime.now().isBefore(deadline)) {
      String? raw;
      if (Platform.isAndroid) {
        try {
          raw = await _channel.invokeMethod<String>('takeOidcCallback');
        } catch (_) {
          raw = null;
        }
      } else {
        final file = _callbackFile();
        if (await file.exists()) {
          try {
            raw = (await file.readAsString()).trim();
            await file.delete();
          } on FileSystemException {
            raw = null;
          }
        }
      }

      if (raw != null && raw.isNotEmpty) {
        final callback = Uri.tryParse(raw.trim());
        if (callback == null) {
          throw const ProviderSignInFailure('Respuesta de inicio de sesión inválida.');
        }
        final error = callback.queryParameters['error'];
        if (error != null && error.isNotEmpty) {
          if (error == 'access_denied') return null;
          final desc = callback.queryParameters['error_description']?.trim();
          throw ProviderSignInFailure(
            desc != null && desc.isNotEmpty ? desc : error,
          );
        }
        final returnedState = callback.queryParameters['state'];
        if (returnedState != state) {
          throw const ProviderSignInFailure('Estado de autenticación inválido.');
        }
        final code = callback.queryParameters['code'];
        if (code == null || code.isEmpty) return null;

        final iss = callback.queryParameters['iss'];
        return DesktopOidcResult(
          code: code,
          codeVerifier: codeVerifier,
          nonce: nonce,
          iss: iss != null && iss.isNotEmpty ? iss : null,
        );
      }

      await Future<void>.delayed(_pollInterval);
    }
    return null;
  }

  static Future<String> _discoverAuthorizationEndpoint(String issuerUrl) async {
    final trimmed = issuerUrl.endsWith('/')
        ? issuerUrl.substring(0, issuerUrl.length - 1)
        : issuerUrl;
    final url = '$trimmed/.well-known/openid-configuration';
    try {
      final response = await Dio().get<dynamic>(url);
      final data = response.data;
      if (data is Map && data['authorization_endpoint'] is String) {
        return data['authorization_endpoint'] as String;
      }
    } on DioException {
      // Handled below.
    }
    throw const ProviderSignInFailure();
  }

  static String _randomUrlSafe(int length) {
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    final random = Random.secure();
    return List.generate(length, (_) => chars[random.nextInt(chars.length)])
        .join();
  }

  static String _base64UrlNoPad(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  /// Minimal pure-Dart SHA-256 (FIPS 180-4) so no extra pub dependency is needed.
  static Uint8List _sha256(List<int> input) {
    const k = <int>[
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
      0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
      0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
      0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
      0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
      0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
      0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
      0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
      0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];

    int rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;

    var h0 = 0x6a09e667;
    var h1 = 0xbb67ae85;
    var h2 = 0x3c6ef372;
    var h3 = 0xa54ff53a;
    var h4 = 0x510e527f;
    var h5 = 0x9b05688c;
    var h6 = 0x1f83d9ab;
    var h7 = 0x5be0cd19;

    final bitLen = input.length * 8;
    final padLen = ((56 - (input.length + 1) % 64) + 64) % 64;
    final data = Uint8List(input.length + 1 + padLen + 8);
    data.setAll(0, input);
    data[input.length] = 0x80;
    final bd = ByteData.view(data.buffer);
    bd.setUint32(data.length - 8, (bitLen >> 32) & 0xffffffff, Endian.big);
    bd.setUint32(data.length - 4, bitLen & 0xffffffff, Endian.big);

    final w = List<int>.filled(64, 0);
    for (var i = 0; i < data.length; i += 64) {
      for (var t = 0; t < 16; t++) {
        w[t] = bd.getUint32(i + t * 4, Endian.big);
      }
      for (var t = 16; t < 64; t++) {
        final s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >> 3);
        final s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >> 10);
        w[t] = (w[t - 16] + s0 + w[t - 7] + s1) & 0xffffffff;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var t = 0; t < 64; t++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final temp1 = (h + s1 + ch + k[t] + w[t]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;

        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }

    final out = Uint8List(32);
    final obd = ByteData.view(out.buffer);
    obd.setUint32(0, h0, Endian.big);
    obd.setUint32(4, h1, Endian.big);
    obd.setUint32(8, h2, Endian.big);
    obd.setUint32(12, h3, Endian.big);
    obd.setUint32(16, h4, Endian.big);
    obd.setUint32(20, h5, Endian.big);
    obd.setUint32(24, h6, Endian.big);
    obd.setUint32(28, h7, Endian.big);
    return out;
  }
}
