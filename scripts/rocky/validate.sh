#!/usr/bin/env bash
set -euo pipefail

# Absolute output directory: the harness runs after `cd` to scratch paths and needs
# stable evidence paths regardless of the caller's working directory.
output=$(realpath -m "$1")
mkdir -p "$output"
# The graphical stage; the soak job overrides this with validate-soak.sh.
ui_script=${OPENIDEA_UI_SCRIPT:-/validation/validate-ui.sh}

cd "$output"
asset=$(find "$PWD" -maxdepth 1 -type f -name '*.AppImage' -print)
test -f "$asset"
sha256sum -c "$(basename "$asset").sha256"
chmod +x "$asset"
test ! -e /opt/conda
test ! -e /opt/openidea-webkit
test "$(getconf GNU_LIBC_VERSION)" = 'glibc 2.34'
cat /etc/rocky-release | tee validation.txt

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
"$asset" --appimage-extract > extract.log
appdir="$scratch/squashfs-root"
test -x "$appdir/AppRun"
test -x "$appdir/usr/libexec/webkit2gtk-4.1/WebKitWebProcess"
test -x "$appdir/usr/libexec/webkit2gtk-4.1/WebKitNetworkProcess"
test -f "$appdir/usr/lib/libstdc++.so.6"
test -f "$appdir/usr/lib/libgcc_s.so.1"

python3 /validation/check-elf.py "$asset" "$appdir" | tee -a "$output/validation.txt"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=127.0.0.1 \
  -addext subjectAltName=IP:127.0.0.1 -keyout tls-key.pem -out tls-cert.pem >/dev/null 2>&1
LD_LIBRARY_PATH="$appdir/usr/lib" \
GIO_EXTRA_MODULES="$appdir/usr/lib/gio/modules" \
XDG_DATA_DIRS="$appdir/usr/share:/usr/local/share:/usr/share" \
LIBGL_DRIVERS_PATH="$appdir/usr/lib/dri" \
__EGL_VENDOR_LIBRARY_DIRS="$appdir/usr/share/glvnd/egl_vendor.d" \
LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe WEBKIT_DISABLE_DMABUF_RENDERER=1 \
  python3 /validation/check-runtime.py "$scratch/tls-cert.pem" "$scratch/tls-key.pem" | tee -a "$output/validation.txt"
export OPENIDEA_VALIDATION_DIR="$output"
export OPENIDEA_VALIDATION_ASSET="$asset"
export XDG_RUNTIME_DIR="$scratch/runtime"
mkdir -m 700 "$XDG_RUNTIME_DIR"
export LC_ALL=C.UTF-8 DISPLAY= GDK_BACKEND=x11 GTK_MODULES=gail:atk-bridge
export APPIMAGE_EXTRACT_AND_RUN=1 LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe

# Test nesting before starting WebKit, which may skip its sandbox in unsupported containers.
"$appdir/usr/bin/bwrap" --ro-bind / / --proc /proc --dev /dev --unshare-all true
dbus-run-session -- xvfb-run -a -s '-screen 0 1600x1000x24 -nolisten tcp' \
  bash "$ui_script"
