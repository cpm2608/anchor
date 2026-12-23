#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?Usage: build-deb.sh <version>}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
BUNDLE_DIR="$ROOT_DIR/mobile/build/linux/x64/release/bundle"
ICON_PATH="$ROOT_DIR/web/public/icons/anchor_icon.png"
if [ ! -f "$ICON_PATH" ]; then
  ICON_PATH="$ROOT_DIR/mobile/assets/icons/splash_logo.png"
fi
DESKTOP_PATH="$ROOT_DIR/packaging/linux/anchor.desktop"
OUT_DIR="$ROOT_DIR/dist"

if [ ! -d "$BUNDLE_DIR" ]; then
  echo "Error: bundle directory not found at $BUNDLE_DIR" >&2
  exit 1
fi

ARCH="amd64"
PKG_NAME="anchor"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

PKG_DIR="$STAGE_DIR/${PKG_NAME}_${VERSION}_${ARCH}"
mkdir -p "$PKG_DIR/DEBIAN"
mkdir -p "$PKG_DIR/opt/anchor"
mkdir -p "$PKG_DIR/usr/bin"
mkdir -p "$PKG_DIR/usr/share/applications"
mkdir -p "$PKG_DIR/usr/share/icons/hicolor/512x512/apps"

cp -a "$BUNDLE_DIR/." "$PKG_DIR/opt/anchor/"
chmod +x "$PKG_DIR/opt/anchor/anchor"
ln -s /opt/anchor/anchor "$PKG_DIR/usr/bin/anchor"

cp "$DESKTOP_PATH" "$PKG_DIR/usr/share/applications/com.zhfahim.anchor.desktop"
cp "$ICON_PATH" "$PKG_DIR/usr/share/icons/hicolor/512x512/apps/com.zhfahim.anchor.png"
ln -s com.zhfahim.anchor.png "$PKG_DIR/usr/share/icons/hicolor/512x512/apps/anchor.png"

INSTALLED_SIZE="$(du -sk "$PKG_DIR" | awk '{print $1}')"

cat > "$PKG_DIR/DEBIAN/control" <<EOF
Package: ${PKG_NAME}
Version: ${VERSION}
Section: utils
Priority: optional
Architecture: ${ARCH}
Installed-Size: ${INSTALLED_SIZE}
Maintainer: cpm2608 <cpm2608@users.noreply.github.com>
Depends: libgtk-3-0, libsecret-1-0, liblzma5, libstdc++6, libjsoncpp25 | libjsoncpp26 | libjsoncpp24
Homepage: https://github.com/ZhFahim/anchor
Description: Offline-first, self-hosted note-taking app
 Anchor is an open-source, offline-first note-taking app that syncs across
 your devices with a self-hosted server.
EOF

cat > "$PKG_DIR/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi
EOF
chmod 0755 "$PKG_DIR/DEBIAN/postinst"

cat > "$PKG_DIR/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi
EOF
chmod 0755 "$PKG_DIR/DEBIAN/postrm"

mkdir -p "$OUT_DIR"
dpkg-deb --build --root-owner-group "$PKG_DIR" "$OUT_DIR/${PKG_NAME}_${VERSION}_${ARCH}.deb"
echo "Built $OUT_DIR/${PKG_NAME}_${VERSION}_${ARCH}.deb"
