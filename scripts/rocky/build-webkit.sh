#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
version=2.54.4
archive="webkitgtk-$version.tar.xz"
prefix=/opt/openidea-webkit
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"

curl --fail --location --retry 3 -o "$archive" "https://webkitgtk.org/releases/$archive"
echo "de57254e61b024d60f2a17455c7bcee50722a118f2b623afa0ad42ad1d2c0b6d  $archive" | sha256sum --check
tar -xf "$archive"
cd "webkitgtk-$version"

# Compatibility patches from Rocky's webkit2gtk3-2.54.2-0.el9_8.2 source RPM.
patch -p1 < "$script_dir/glib-2-68.patch"
patch -p1 < "$script_dir/icu-67.patch"

source /opt/rh/gcc-toolset-15/enable
cmake -S . -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
  -DCMAKE_INSTALL_LIBDIR=lib -DPORT=GTK -DUSE_GTK4=OFF \
  -DENABLE_BUBBLEWRAP_SANDBOX=ON -DENABLE_DOCUMENTATION=OFF \
  -DENABLE_INTROSPECTION=OFF -DENABLE_MINIBROWSER=OFF -DENABLE_WEBDRIVER=OFF \
  -DENABLE_SPEECH_SYNTHESIS=OFF -DENABLE_GAMEPAD=OFF \
  -DUSE_AVIF=OFF -DUSE_JPEGXL=OFF -DUSE_GSTREAMER_TRANSCODER=OFF \
  -DUSE_LIBBACKTRACE=OFF -DUSE_SYSTEM_SYSPROF_CAPTURE=OFF
cmake --build build --parallel "${WEBKIT_BUILD_JOBS:-2}"
cmake --install build --strip
PKG_CONFIG_PATH="$prefix/lib/pkgconfig" pkg-config --exact-version "$version" webkit2gtk-4.1
