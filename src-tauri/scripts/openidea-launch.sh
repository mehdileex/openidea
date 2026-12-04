#!/usr/bin/env bash
set -euo pipefail

appdir=$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")
usr="$appdir/usr"
export OPENIDEA_APPDIR="$appdir"
export LD_LIBRARY_PATH="$usr/lib"
export XDG_DATA_DIRS="$usr/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
export GIO_EXTRA_MODULES="$usr/lib/gio/modules"
export GST_PLUGIN_SYSTEM_PATH_1_0="$usr/lib/gstreamer-1.0"
export GST_PLUGIN_SCANNER_1_0="$usr/libexec/gstreamer-1.0/gst-plugin-scanner"
export WEBKIT_INJECTED_BUNDLE_PATH="$usr/lib/webkit2gtk-4.1/injected-bundle"
export WEBKIT_FORCE_SANDBOX=1
unset WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS

if ! compgen -G '/dev/dri/renderD*' > /dev/null; then
  export LIBGL_ALWAYS_SOFTWARE=1
  export GALLIUM_DRIVER=llvmpipe
  if [ -d "$usr/lib/dri" ]; then
    export LIBGL_DRIVERS_PATH="$usr/lib/dri"
  fi
fi

if ! "$usr/bin/bwrap" --ro-bind / / --proc /proc --dev /dev --unshare-all true; then
  echo "OpenIDEA requires unprivileged user namespaces for its WebKit sandbox." >&2
  exit 1
fi

exec "$usr/bin/openidea" "$@"
