#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?Usage: build-rpm.sh <version>}"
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

# RPM Version cannot contain '-' (replace with '~' for prereleases)
RPM_VERSION="${VERSION//-/\~}"
RPM_ARCH="x86_64"
TOPDIR="$(mktemp -d)"
trap 'rm -rf "$TOPDIR"' EXIT

mkdir -p "$TOPDIR"/{BUILD,RPMS,SOURCES,SPECS,SRPMS}

cat > "$TOPDIR/SPECS/anchor.spec" <<EOF
%global __os_install_post %{nil}
%global debug_package %{nil}
AutoReqProv: no

Name:           anchor
Version:        ${RPM_VERSION}
Release:        1%{?dist}
Summary:        Offline-first, self-hosted note-taking app
License:        AGPL-3.0-only
URL:            https://github.com/ZhFahim/anchor
BuildArch:      ${RPM_ARCH}

Requires:       gtk3
Requires:       libsecret
Requires:       jsoncpp
Requires:       xz-libs

%description
Anchor is an open-source, offline-first note-taking app that syncs across
your devices with a self-hosted server.

%install
mkdir -p %{buildroot}/opt/anchor
mkdir -p %{buildroot}/usr/bin
mkdir -p %{buildroot}/usr/share/applications
mkdir -p %{buildroot}/usr/share/icons/hicolor/512x512/apps

cp -a "${BUNDLE_DIR}/." %{buildroot}/opt/anchor/
chmod +x %{buildroot}/opt/anchor/anchor
ln -s /opt/anchor/anchor %{buildroot}/usr/bin/anchor

install -m 0644 "${DESKTOP_PATH}" %{buildroot}/usr/share/applications/com.zhfahim.anchor.desktop
install -m 0644 "${ICON_PATH}" %{buildroot}/usr/share/icons/hicolor/512x512/apps/com.zhfahim.anchor.png
ln -s com.zhfahim.anchor.png %{buildroot}/usr/share/icons/hicolor/512x512/apps/anchor.png

%post
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi

%postun
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor || true
fi

%files
/opt/anchor
/usr/bin/anchor
/usr/share/applications/com.zhfahim.anchor.desktop
/usr/share/icons/hicolor/512x512/apps/com.zhfahim.anchor.png
/usr/share/icons/hicolor/512x512/apps/anchor.png
EOF

rpmbuild --define "_topdir $TOPDIR" --define "dist %{nil}" -bb "$TOPDIR/SPECS/anchor.spec"

mkdir -p "$OUT_DIR"
find "$TOPDIR/RPMS" -name '*.rpm' -exec cp {} "$OUT_DIR/" \;
ls -la "$OUT_DIR"/*.rpm
