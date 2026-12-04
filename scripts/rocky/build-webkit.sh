#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
version=2.54.4
prefix=/opt/openidea-webkit
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"

fetch_source() {
  local base=$1 name=$2 checksum=$3
  curl --fail --location --retry 3 -o "$name.tar.xz" "$base/$name.tar.xz"
  echo "$checksum  $name.tar.xz" | sha256sum --check
  tar -xf "$name.tar.xz"
}

fetch_source https://download.gnome.org/sources/glib/2.86 glib-2.86.5 \
  ce85a947bb8b3c0204dbeff79aec39bcb46371c6fafb64ba5b8726c71e038d5f
fetch_source https://download.gnome.org/sources/libsoup/3.8 libsoup-3.8.1 \
  5013dcef9136f6f861e6529fca578af50c1f52a39219027fb5aff652d1371a04
fetch_source https://webkitgtk.org/releases "webkitgtk-$version" \
  de57254e61b024d60f2a17455c7bcee50722a118f2b623afa0ad42ad1d2c0b6d

python3 -m venv meson-env
meson-env/bin/pip install --disable-pip-version-check meson==1.8.5
meson="$work/meson-env/bin/meson"
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
export LD_LIBRARY_PATH="$prefix/lib"
export GIO_EXTRA_MODULES=/usr/lib64/gio/modules

"$meson" setup glib-build glib-2.86.5 --prefix="$prefix" --libdir=lib --wrap-mode=nofallback \
  --buildtype=release -Dtests=false -Dintrospection=disabled -Dsysprof=disabled
"$meson" compile -C glib-build
"$meson" install -C glib-build --strip

"$meson" setup soup-build libsoup-3.8.1 --prefix="$prefix" --libdir=lib --wrap-mode=nofallback \
  --buildtype=release -Dtests=false -Dintrospection=disabled -Ddocs=disabled -Dvapi=disabled -Dsysprof=disabled
"$meson" compile -C soup-build
"$meson" install -C soup-build --strip

cd "webkitgtk-$version"
# Compatibility patch from Rocky's webkit2gtk3-2.54.2-0.el9_8.2 source RPM.
patch -p1 < "$script_dir/icu-67.patch"
python3 "$script_dir/relocate-webkit.py"

set +u
source /opt/rh/gcc-toolset-15/enable
set -u
cmake -S . -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
  -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_PREFIX_PATH="$prefix" -DPORT=GTK -DUSE_GTK4=OFF \
  -DENABLE_BUBBLEWRAP_SANDBOX=ON -DENABLE_DOCUMENTATION=OFF \
  -DENABLE_INTROSPECTION=OFF -DENABLE_MINIBROWSER=OFF -DENABLE_WEBDRIVER=OFF \
  -DENABLE_SPEECH_SYNTHESIS=OFF -DENABLE_GAMEPAD=OFF \
  -DUSE_AVIF=OFF -DUSE_JPEGXL=OFF -DUSE_GSTREAMER_TRANSCODER=OFF \
  -DUSE_LIBBACKTRACE=OFF -DUSE_SYSTEM_SYSPROF_CAPTURE=OFF
cmake --build build --parallel "${WEBKIT_BUILD_JOBS:-2}"
cmake --install build --strip
PKG_CONFIG_PATH="$prefix/lib/pkgconfig" pkg-config --exact-version "$version" webkit2gtk-4.1
