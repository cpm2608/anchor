#!/usr/bin/env python3
"""Injects external-browser OIDC sign-in for Linux/Windows into auth_repository.dart.

Works across both older tags (like v0.18.1, before #118/2FA) and newer main commits.
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent
AUTH_REPO = ROOT / "mobile/lib/features/auth/data/repository/auth_repository.dart"
AUTH_SERVICE = ROOT / "mobile/lib/features/auth/data/remote/auth_service.dart"

src = AUTH_REPO.read_text(encoding="utf-8")
if "DesktopOidc.authorize" in src:
    print("DesktopOidc already applied to auth_repository.dart")
    sys.exit(0)

service_src = AUTH_SERVICE.read_text(encoding="utf-8") if AUTH_SERVICE.exists() else ""
has_endpoints = "getOidcEndpoints(" in service_src
has_mobile_code = "exchangeOidcMobileCode(" in service_src
save_fn = "saveSession" if "Future<User> saveSession(" in src else "_saveSession"

# 1. Ensure dart:io and desktop_oidc.dart imports exist.
if "import 'dart:io';" not in src:
    src = "import 'dart:io';\n" + src
if "import '../desktop_oidc.dart';" not in src:
    src = src.replace(
        "import '../remote/auth_service.dart';",
        "import '../desktop_oidc.dart';\nimport '../remote/auth_service.dart';",
        1,
    )

# 2. Build the desktop OIDC branch tailored to the checked-out AuthService API.
endpoints_line = (
    "      final endpoints = await _authService.getOidcEndpoints();\n"
    "      final authEndpoint = endpoints?.authorizationEndpoint;\n"
    if has_endpoints
    else "      const String? authEndpoint = null;\n"
)

if has_mobile_code:
    exchange_block = (
        "      final session = await _authService.exchangeOidcMobileCode(\n"
        "        result.code,\n"
        "        result.codeVerifier,\n"
        "        nonce: result.nonce,\n"
        "        iss: result.iss,\n"
        "      );\n"
        f"      if (session == null) throw const ProviderSignInFailure();\n"
        f"      return {save_fn}(session);\n"
    )
else:
    exchange_block = (
        "      final tokenUrl = issuerUrl.endsWith('/')\n"
        "          ? '${issuerUrl.substring(0, issuerUrl.length - 1)}/.well-known/openid-configuration'\n"
        "          : '$issuerUrl/.well-known/openid-configuration';\n"
        "      final meta = await Dio().get<dynamic>(tokenUrl);\n"
        "      final tokenEndpoint = (meta.data as Map)['token_endpoint'] as String;\n"
        "      final tokRes = await Dio().post<dynamic>(\n"
        "        tokenEndpoint,\n"
        "        data: {\n"
        "          'grant_type': 'authorization_code',\n"
        "          'client_id': clientId,\n"
        "          'code': result.code,\n"
        "          'code_verifier': result.codeVerifier,\n"
        "          'redirect_uri': _oidcRedirectUri,\n"
        "        },\n"
        "        options: Options(contentType: Headers.formUrlEncodedContentType),\n"
        "      );\n"
        "      final accessToken = (tokRes.data as Map)['access_token'] as String?;\n"
        "      if (accessToken == null || accessToken.isEmpty) return null;\n"
        f"      return {save_fn}(await _authService.exchangeOidcMobileToken(accessToken));\n"
    )

desktop_snippet = (
    "    if (Platform.isLinux || Platform.isWindows) {\n"
    f"{endpoints_line}"
    "      final result = await DesktopOidc.authorize(\n"
    "        clientId: clientId,\n"
    "        redirectUri: _oidcRedirectUri,\n"
    "        issuerUrl: issuerUrl,\n"
    "        authorizationEndpoint: authEndpoint,\n"
    "      );\n"
    "      if (result == null) return null;\n"
    f"{exchange_block}"
    "    }\n\n"
)

# If exchangeOidcMobileCode is absent, we also need Dio import.
if not has_mobile_code and "import 'package:dio/dio.dart';" not in src:
    src = "import 'package:dio/dio.dart';\n" + src

# Insert right before FlutterAppAuth request creation.
m = None
for pattern in (
    r"^[ \t]*final provider = await _providerFor\(",
    r"^[ \t]*final request = AuthorizationTokenRequest\(",
    r"^[ \t]*final AuthorizationResponse result;",
    r"^[ \t]*final AuthorizationTokenResponse result;",
    r"^[ \t]*result = await FlutterAppAuth\(\)\.authorize",
    r"^[ \t]*final result = await FlutterAppAuth\(\)\.authorize",
):
    m = re.search(pattern, src, re.MULTILINE)
    if m:
        break
if not m:
    print("Error: could not locate FlutterAppAuth authorize call in auth_repository.dart", file=sys.stderr)
    sys.exit(1)

src = src[:m.start()] + desktop_snippet + src[m.start():]

# 3. Also short-circuit endProviderSession on desktop if present.
src = src.replace(
    "Future<void> endProviderSession(ProviderSignOut signOut) async {\n    try {",
    "Future<void> endProviderSession(ProviderSignOut signOut) async {\n    if (Platform.isLinux || Platform.isWindows) return;\n    try {",
    1,
)

AUTH_REPO.write_text(src, encoding="utf-8")
print(
    f"Patched auth_repository.dart successfully "
    f"(has_endpoints={has_endpoints}, has_mobile_code={has_mobile_code})"
)
