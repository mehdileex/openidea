#!/usr/bin/env bash
set -euo pipefail

appdir=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")
usr="$appdir/usr"
export OPENIDEA_APPDIR="$appdir"
export LD_LIBRARY_PATH="$usr/lib"
export XDG_DATA_DIRS="$usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
export FONTCONFIG_FILE="${FONTCONFIG_FILE:-$usr/etc/fonts/fonts.conf}"
export GDK_PIXBUF_MODULE_FILE="$usr/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache"
export GTK_PATH="$usr/lib/gtk-3.0"
export GIO_EXTRA_MODULES="$usr/lib/gio/modules"
export GST_PLUGIN_SYSTEM_PATH_1_0="$usr/lib/gstreamer-1.0"
export GST_PLUGIN_SCANNER_1_0="$usr/libexec/gstreamer-1.0/gst-plugin-scanner"
export WEBKIT_INJECTED_BUNDLE_PATH="$usr/lib/webkit2gtk-4.1/injected-bundle"
export WEBKIT_FORCE_SANDBOX=1
unset WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS

usable_gpu=false
for device in /dev/dri/renderD*; do
  if [[ -r "$device" && -w "$device" ]]; then
    usable_gpu=true
    break
  fi
done
if [[ "$usable_gpu" == false || ${LIBGL_ALWAYS_SOFTWARE:-0} == 1 ]]; then
  export LIBGL_ALWAYS_SOFTWARE=1
  export GALLIUM_DRIVER=llvmpipe
  export WEBKIT_DISABLE_DMABUF_RENDERER=1
  if [ -d "$usr/lib/dri" ]; then
    export LIBGL_DRIVERS_PATH="$usr/lib/dri"
    export __EGL_VENDOR_LIBRARY_DIRS="$usr/share/glvnd/egl_vendor.d"
  fi
fi

if ! "$usr/bin/bwrap" --ro-bind / / --proc /proc --dev /dev --unshare-all true; then
  echo "OpenIDEA requires unprivileged user namespaces for its WebKit sandbox." >&2
  exit 1
fi

exec "$usr/bin/openidea" "$@"
