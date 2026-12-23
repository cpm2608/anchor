import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../domain/auth_failure.dart';

class WebSessionBridge {
  WebSessionBridge._();

  static const copySnippet =
      "copy(JSON.stringify({access_token:localStorage.getItem('access_token'),refresh_token:localStorage.getItem('refresh_token')}))";

  static final ValueNotifier<_WebLoginRequest?> _request = ValueNotifier(null);

  /// Opens `<serverUrl>/api/auth/oidc/initiate` in the default external browser
  /// and displays a Spanish overlay allowing the user to complete sign-in by
  /// pasting either the callback `?code=...` URL/code or the session JSON
  /// (`access_token` + `refresh_token`) from their browser.
  static Future<Map<String, dynamic>?> signInViaBrowser(
    String serverUrl,
  ) async {
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      throw const ProviderSignInFailure(
        'No se encontró la URL del servidor.',
      );
    }

    final initiateUrl = Uri.parse('$base/api/auth/oidc/initiate');
    await launchUrl(initiateUrl, mode: LaunchMode.externalApplication);

    final completer = Completer<Map<String, dynamic>?>();
    _request.value = _WebLoginRequest(
      serverUrl: base,
      initiateUrl: initiateUrl,
      completer: completer,
    );
    return completer.future;
  }

  static Future<Map<String, dynamic>> resolveInput(
    String serverUrl,
    String rawInput,
  ) async {
    final text = rawInput.trim();
    if (text.isEmpty) {
      throw const ProviderSignInFailure(
        'Pega el código o la sesión JSON del navegador.',
      );
    }

    // 1. JSON with access_token (and optional refresh_token)
    if (text.startsWith('{')) {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        final accessToken = decoded['access_token'];
        final refreshToken = decoded['refresh_token'];
        if (accessToken is String && accessToken.isNotEmpty) {
          final dio = Dio(
            BaseOptions(
              baseUrl: serverUrl,
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 15),
              headers: {'Authorization': 'Bearer $accessToken'},
            ),
          );
          final profileRes = await dio.get<dynamic>('/api/auth/profile');
          final user = profileRes.data;
          return <String, dynamic>{
            'access_token': accessToken,
            if (refreshToken is String && refreshToken.isNotEmpty)
              'refresh_token': refreshToken,
            if (user is Map<String, dynamic>) 'user': user,
          };
        }
      }
      throw const ProviderSignInFailure(
        'El JSON no contiene un access_token válido.',
      );
    }

    // 2. Full URL containing ?code=... or raw one-time exchange code
    String code = text;
    final parsed = Uri.tryParse(text);
    if (parsed != null && parsed.queryParameters['code'] != null) {
      code = parsed.queryParameters['code']!.trim();
    }

    final dio = Dio(
      BaseOptions(
        baseUrl: serverUrl,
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
}

class _WebLoginRequest {
  _WebLoginRequest({
    required this.serverUrl,
    required this.initiateUrl,
    required this.completer,
  });

  final String serverUrl;
  final Uri initiateUrl;
  final Completer<Map<String, dynamic>?> completer;
}

/// Overlay widget placed inside MaterialApp.router's builder so it can display
/// the external-browser sign-in helper without needing a Navigator context.
class WebLoginHost extends StatefulWidget {
  const WebLoginHost({super.key});

  @override
  State<WebLoginHost> createState() => _WebLoginHostState();
}

class _WebLoginHostState extends State<WebLoginHost> {
  final _controller = TextEditingController();
  bool _busy = false;
  bool _copied = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close(_WebLoginRequest req, Map<String, dynamic>? result) {
    _controller.clear();
    _error = null;
    _busy = false;
    _copied = false;
    WebSessionBridge._request.value = null;
    if (!req.completer.isCompleted) {
      req.completer.complete(result);
    }
  }

  Future<void> _submit(_WebLoginRequest req) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await WebSessionBridge.resolveInput(
        req.serverUrl,
        _controller.text,
      );
      if (!mounted) return;
      _close(req, session);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error =
            'No se pudo completar el inicio de sesión. Verifica que hayas copiado el comando o código correcto.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<_WebLoginRequest?>(
      valueListenable: WebSessionBridge._request,
      builder: (context, req, _) {
        if (req == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        return ColoredBox(
          color: Colors.black54,
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Material(
                  elevation: 12,
                  borderRadius: BorderRadius.circular(18),
                  color: theme.colorScheme.surfaceContainerHigh,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Iniciar sesión con Google (navegador)',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '1. Se abrió tu navegador en:\n${req.serverUrl}\n'
                          '2. Inicia sesión con Google allí.\n'
                          '3. En la pestaña de Anchor abierta en el navegador, presiona F12 → Consola, pega el comando copiado y presiona Enter.\n'
                          '4. Pega el resultado aquí abajo.',
                          style: theme.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton(
                              onPressed: _busy
                                  ? null
                                  : () => launchUrl(
                                        req.initiateUrl,
                                        mode: LaunchMode.externalApplication,
                                      ),
                              child: const Text('Abrir navegador'),
                            ),
                            OutlinedButton(
                              onPressed: _busy
                                  ? null
                                  : () async {
                                      await Clipboard.setData(
                                        const ClipboardData(
                                          text: WebSessionBridge.copySnippet,
                                        ),
                                      );
                                      if (!mounted) return;
                                      setState(() => _copied = true);
                                    },
                              child: Text(
                                _copied ? '¡Comando copiado!' : 'Copiar comando',
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _controller,
                          minLines: 2,
                          maxLines: 4,
                          enabled: !_busy,
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            labelText: 'Sesión JSON o código ?code=...',
                            hintText: '{"access_token":"...","refresh_token":"..."}',
                          ),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _error!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: _busy ? null : () => _close(req, null),
                              child: const Text('Cancelar'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: _busy ? null : () => _submit(req),
                              child: Text(
                                _busy ? 'Validando...' : 'Iniciar sesión',
                              ),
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
      },
    );
  }
}
