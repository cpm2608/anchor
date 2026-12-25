#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?Usage: build-flatpak.sh <version>}"
ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
BUNDLE_DIR="$ROOT_DIR/mobile/build/linux/x64/release/bundle"
ICON_PATH="$ROOT_DIR/web/public/icons/anchor_icon.png"
if [ ! -f "$ICON_PATH" ]; then
  ICON_PATH="$ROOT_DIR/mobile/assets/icons/splash_logo.png"
fi
DESKTOP_PATH="$ROOT_DIR/packaging/linux/anchor.desktop"
METAINFO_PATH="$ROOT_DIR/packaging/linux/com.zhfahim.anchor.metainfo.xml"
OUT_DIR="$ROOT_DIR/dist"

if [ ! -d "$BUNDLE_DIR" ]; then
  echo "Error: bundle directory not found at $BUNDLE_DIR" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

STAGE_DIR="$WORK_DIR/stage"
BUILD_DIR="$WORK_DIR/build"
REPO_DIR="$WORK_DIR/repo"
mkdir -p "$STAGE_DIR/anchor" "$STAGE_DIR/share/applications" "$STAGE_DIR/share/icons/hicolor/512x512/apps" "$STAGE_DIR/share/metainfo"

cp -a "$BUNDLE_DIR/." "$STAGE_DIR/anchor/"
chmod +x "$STAGE_DIR/anchor/anchor"

# Inside Flatpak, Exec should call `anchor` on PATH (/app/bin/anchor).
sed 's|Exec=/usr/bin/anchor|Exec=anchor|g' "$DESKTOP_PATH" > "$STAGE_DIR/share/applications/com.zhfahim.anchor.desktop"
cp "$ICON_PATH" "$STAGE_DIR/share/icons/hicolor/512x512/apps/com.zhfahim.anchor.png"
cp "$METAINFO_PATH" "$STAGE_DIR/share/metainfo/com.zhfahim.anchor.metainfo.xml"

cat > "$WORK_DIR/com.zhfahim.anchor.yml" <<EOF
app-id: com.zhfahim.anchor
runtime: org.gnome.Platform
runtime-version: '47'
sdk: org.gnome.Sdk
command: anchor
finish-args:
  - --share=ipc
  - --socket=fallback-x11
  - --socket=wayland
  - --socket=pulseaudio
  - --device=dri
  - --share=network
  - --filesystem=xdg-config/anchor:create
  - --talk-name=org.freedesktop.secrets
  - --talk-name=org.freedesktop.portal.Desktop
  - --talk-name=org.freedesktop.Flatpak
modules:
  - name: anchor
    buildsystem: simple
    build-commands:
      - mkdir -p /app/anchor /app/bin /app/share/applications /app/share/icons/hicolor/512x512/apps /app/share/metainfo
      - cp -a anchor/. /app/anchor/
      - ln -sf /app/anchor/anchor /app/bin/anchor
      - cp share/applications/com.zhfahim.anchor.desktop /app/share/applications/com.zhfahim.anchor.desktop
      - cp share/icons/hicolor/512x512/apps/com.zhfahim.anchor.png /app/share/icons/hicolor/512x512/apps/com.zhfahim.anchor.png
      - cp share/metainfo/com.zhfahim.anchor.metainfo.xml /app/share/metainfo/com.zhfahim.anchor.metainfo.xml
    sources:
      - type: dir
        path: ${STAGE_DIR}
EOF

flatpak-builder --user --force-clean --disable-rofiles-fuse --repo="$REPO_DIR" "$BUILD_DIR" "$WORK_DIR/com.zhfahim.anchor.yml"

mkdir -p "$OUT_DIR"
flatpak build-bundle "$REPO_DIR" "$OUT_DIR/anchor-${VERSION}-x86_64.flatpak" com.zhfahim.anchor
ls -lh "$OUT_DIR/anchor-${VERSION}-x86_64.flatpak"
