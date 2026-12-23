#!/usr/bin/env python3
"""Applies all fork customizations on top of any upstream ZhFahim/anchor tag:

1. External-browser OIDC/Google sign-in on Linux, Windows, and Android.
2. In-app auto-updater pointing to cpm2608/anchor releases (.exe, .deb, .rpm, .apk).
3. Spanish (es) as the default language across all platforms.
4. Android APK signing fallback (uses ANDROID_KEYSTORE_BASE64 if provided,
   otherwise signs with debug key so CI always produces an installable APK).
5. Android FileProvider + REQUEST_INSTALL_PACKAGES + anchor:// intent filter.
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent


def patch_auth_repository() -> None:
    auth_repo = ROOT / "mobile/lib/features/auth/data/repository/auth_repository.dart"
    auth_service = ROOT / "mobile/lib/features/auth/data/remote/auth_service.dart"
    src = auth_repo.read_text(encoding="utf-8")
    if "DesktopOidc.authorize" in src:
        print("[auth_repository] already patched")
        return

    service_src = auth_service.read_text(encoding="utf-8") if auth_service.exists() else ""
    has_endpoints = "getOidcEndpoints(" in service_src
    has_mobile_code = "exchangeOidcMobileCode(" in service_src
    save_fn = "saveSession" if "Future<User> saveSession(" in src else "_saveSession"

    if "import 'dart:io';" not in src:
        src = "import 'dart:io';\n" + src
    if "import '../desktop_oidc.dart';" not in src:
        src = src.replace(
            "import '../remote/auth_service.dart';",
            "import '../desktop_oidc.dart';\nimport '../remote/auth_service.dart';",
            1,
        )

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
            "      if (session == null) throw const ProviderSignInFailure();\n"
            f"      return {save_fn}(session);\n"
        )
    else:
        if "import 'package:dio/dio.dart';" not in src:
            src = "import 'package:dio/dio.dart';\n" + src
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

    snippet = (
        "    if (Platform.isLinux || Platform.isWindows || Platform.isAndroid) {\n"
        f"{endpoints_line}"
        "      final resolvedAuthEndpoint = await DesktopOidc.resolveAuthorizationEndpoint(\n"
        "        issuerUrl: issuerUrl,\n"
        "        authorizationEndpoint: authEndpoint,\n"
        "      );\n"
        "      if (DesktopOidc.isGoogleEndpoint(resolvedAuthEndpoint) || DesktopOidc.isGoogleEndpoint(issuerUrl)) {\n"
        "        final serverUrl = await _storage.read(key: StorageKeys.serverUrl) ?? '';\n"
        "        final session = await DesktopOidc.authorizeViaServerWeb(serverUrl);\n"
        "        if (session == null) return null;\n"
        f"        return {save_fn}(session);\n"
        "      }\n"
        "      final result = await DesktopOidc.authorize(\n"
        "        clientId: clientId,\n"
        "        redirectUri: _oidcRedirectUri,\n"
        "        issuerUrl: issuerUrl,\n"
        "        authorizationEndpoint: resolvedAuthEndpoint,\n"
        "      );\n"
        "      if (result == null) return null;\n"
        f"{exchange_block}"
        "    }\n\n"
    )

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
        raise RuntimeError("Could not locate FlutterAppAuth authorize call in auth_repository.dart")

    src = src[:m.start()] + snippet + src[m.start():]
    src = src.replace(
        "Future<void> endProviderSession(ProviderSignOut signOut) async {\n    try {",
        "Future<void> endProviderSession(ProviderSignOut signOut) async {\n    if (Platform.isLinux || Platform.isWindows || Platform.isAndroid) return;\n    try {",
        1,
    )
    auth_repo.write_text(src, encoding="utf-8")
    print(f"[auth_repository] patched (has_endpoints={has_endpoints}, has_mobile_code={has_mobile_code}, save_fn={save_fn})")


def patch_main_dart() -> None:
    path = ROOT / "mobile/lib/main.dart"
    src = path.read_text(encoding="utf-8")

    if "core/update/app_updater.dart" not in src:
        src = "import 'core/update/app_updater.dart';\n" + src

    if "AppUpdateHost()" not in src:
        if "LegacyMaterialBridge(child: BackdropGroup(child: child!))" in src:
            src = src.replace(
                "LegacyMaterialBridge(child: BackdropGroup(child: child!))",
                "LegacyMaterialBridge(child: BackdropGroup(child: Stack(children: [child!, const AppUpdateHost()])))",
                1,
            )
        else:
            src = re.sub(
                r"(builder:\s*\([^)]*\)\s*=>\s*)([^,\n]+)",
                r"\1Stack(children: [\2, const AppUpdateHost()])",
                src,
                count=1,
            )

    if "locale: const Locale('es')" not in src:
        src = src.replace(
            "supportedLocales: AppLocalizations.supportedLocales,",
            "locale: const Locale('es'),\n      supportedLocales: AppLocalizations.supportedLocales,",
            1,
        )

    path.write_text(src, encoding="utf-8")
    print("[main.dart] patched (locale=es + AppUpdateHost)")


def patch_l10n_dart() -> None:
    path = ROOT / "mobile/lib/l10n/l10n.dart"
    if not path.exists():
        print("[l10n.dart] not found, skipping")
        return
    src = path.read_text(encoding="utf-8")
    src = src.replace(
        "final _english = lookupAppLocalizations(const Locale('en'));",
        "final _english = lookupAppLocalizations(const Locale('es'));",
    )
    if "return const Locale('es');" not in src:
        src = src.replace(
            "Locale appLocaleFor(List<Locale>? phone, Iterable<Locale> supported) {",
            "Locale appLocaleFor(List<Locale>? phone, Iterable<Locale> supported) {\n  if (supported.any((l) => l.languageCode == 'es')) {\n    return const Locale('es');\n  }",
            1,
        )
    path.write_text(src, encoding="utf-8")
    print("[l10n.dart] patched (default es)")


def patch_android_manifest() -> None:
    path = ROOT / "mobile/android/app/src/main/AndroidManifest.xml"
    src = path.read_text(encoding="utf-8")

    if 'xmlns:tools=' not in src:
        src = src.replace(
            '<manifest xmlns:android="http://schemas.android.com/apk/res/android">',
            '<manifest xmlns:android="http://schemas.android.com/apk/res/android"\n    xmlns:tools="http://schemas.android.com/tools">',
            1,
        )

    if 'android.permission.REQUEST_INSTALL_PACKAGES' not in src:
        src = src.replace(
            '<uses-permission android:name="android.permission.INTERNET"/>',
            '<uses-permission android:name="android.permission.INTERNET"/>\n    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>',
            1,
        )

    if 'android:scheme="anchor"' not in src:
        intent_block = (
            '            <intent-filter>\n'
            '                <action android:name="android.intent.action.VIEW"/>\n'
            '                <category android:name="android.intent.category.DEFAULT"/>\n'
            '                <category android:name="android.intent.category.BROWSABLE"/>\n'
            '                <data android:scheme="anchor" android:host="oidc" android:pathPrefix="/callback"/>\n'
            '            </intent-filter>\n'
        )
        src = src.replace(
            '        </activity>',
            intent_block + '        </activity>',
            1,
        )

    if 'androidx.core.content.FileProvider' not in src:
        provider_block = (
            '        <provider\n'
            '            android:name="androidx.core.content.FileProvider"\n'
            '            android:authorities="${applicationId}.fileprovider"\n'
            '            android:exported="false"\n'
            '            android:grantUriPermissions="true">\n'
            '            <meta-data\n'
            '                android:name="android.support.FILE_PROVIDER_PATHS"\n'
            '                android:resource="@xml/file_paths" />\n'
            '        </provider>\n'
            '        <activity\n'
            '            android:name="net.openid.appauth.RedirectUriReceiverActivity"\n'
            '            tools:node="remove" />\n'
        )
        src = src.replace('    </application>', provider_block + '    </application>', 1)

    path.write_text(src, encoding="utf-8")
    print("[AndroidManifest.xml] patched")


def patch_android_main_activity() -> None:
    path = ROOT / "mobile/android/app/src/main/kotlin/com/zhfahim/anchor/MainActivity.kt"
    src = path.read_text(encoding="utf-8")

    if "ForkBridgePlugin" not in src:
        src = src.replace(
            "super.onCreate(savedInstanceState)",
            "super.onCreate(savedInstanceState)\n        ForkBridgePlugin.captureOidcIntent(intent)",
            1,
        )
        src = src.replace(
            "flutterEngine.plugins.add(WidgetsPlugin())",
            "flutterEngine.plugins.add(WidgetsPlugin())\n        flutterEngine.plugins.add(ForkBridgePlugin())",
            1,
        )
        if "override fun onNewIntent(" not in src:
            src = src.replace(
                "    override fun onResume() {",
                "    override fun onNewIntent(intent: Intent) {\n"
                "        super.onNewIntent(intent)\n"
                "        setIntent(intent)\n"
                "        ForkBridgePlugin.captureOidcIntent(intent)\n"
                "    }\n\n"
                "    override fun onResume() {",
                1,
            )
        path.write_text(src, encoding="utf-8")
        print("[MainActivity.kt] patched")
    else:
        print("[MainActivity.kt] already patched")


def patch_android_gradle() -> None:
    path = ROOT / "mobile/android/app/build.gradle.kts"
    src = path.read_text(encoding="utf-8")
    old_block = """    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = keystoreProperties["storeFile"]?.let { file(it) }
            storePassword = keystoreProperties["storePassword"] as String
        }
    }"""
    new_block = """    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = keystoreProperties["storeFile"]?.let { file(it) }
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }"""
    if old_block in src:
        src = src.replace(old_block, new_block, 1)
        src = src.replace(
            'signingConfig = signingConfigs.getByName("release")',
            'signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")',
            1,
        )
        path.write_text(src, encoding="utf-8")
        print("[build.gradle.kts] patched (safe release signing fallback)")
    else:
        print("[build.gradle.kts] signing block already custom/patched")


def patch_android_locales() -> None:
    path = ROOT / "mobile/android/app/src/main/res/xml/locales_config.xml"
    if not path.exists():
        return
    src = path.read_text(encoding="utf-8")
    if 'android:name="es"' not in src:
        src = src.replace(
            '</locale-config>',
            '    <locale android:name="es"/>\n</locale-config>',
            1,
        )
        path.write_text(src, encoding="utf-8")
        print("[locales_config.xml] added es")


def patch_secure_storage() -> None:
    provider = ROOT / "mobile/lib/core/storage/secure_storage_provider.dart"
    if provider.exists():
        src = provider.read_text(encoding="utf-8")
        if "desktop_persistent_storage.dart" not in src:
            src = "import 'desktop_persistent_storage.dart';\n" + src
            src = src.replace(
                "const FlutterSecureStorage()",
                "createAppSecureStorage()",
            )
            provider.write_text(src, encoding="utf-8")
            print("[secure_storage_provider.dart] patched")

    bootstrap = ROOT / "mobile/lib/app/bootstrap.dart"
    if bootstrap.exists():
        src = bootstrap.read_text(encoding="utf-8")
        if "desktop_persistent_storage.dart" not in src:
            src = "import '../core/storage/desktop_persistent_storage.dart';\n" + src
            src = src.replace(
                "FlutterSecureStorage storage = const FlutterSecureStorage(),",
                "FlutterSecureStorage? storage,",
                1,
            )
            src = src.replace(
                "WidgetsFlutterBinding.ensureInitialized();",
                "final store = storage ?? createAppSecureStorage();\n  WidgetsFlutterBinding.ensureInitialized();",
                1,
            )
            # Replace storage parameter usages inside initializeApp with store
            m = src.find("Future<AppBootstrap> initializeApp(")
            if m != -1:
                head = src[:m]
                tail = src[m:]
                # Only replace standalone `storage` after `final store = storage ?? ...`
                marker = "final store = storage ?? createAppSecureStorage();"
                mi = tail.find(marker)
                if mi != -1:
                    before = tail[: mi + len(marker)]
                    after = tail[mi + len(marker) :]
                    after = re.sub(r"\bstorage\b", "store", after)
                    src = head + before + after
            bootstrap.write_text(src, encoding="utf-8")
            print("[bootstrap.dart] patched")


def main() -> None:
    patch_auth_repository()
    patch_main_dart()
    patch_l10n_dart()
    patch_secure_storage()
    patch_android_manifest()
    patch_android_main_activity()
    patch_android_gradle()
    patch_android_locales()
    print("All fork patches applied successfully.")


if __name__ == "__main__":
    main()
