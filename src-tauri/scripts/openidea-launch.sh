#!/usr/bin/env bash
set -euo pipefail
#
# openidea-launch - Launcher wrapper for the OpenIDEA AppImage.
#
# This script derives the AppImage AppDir from its own location ($0),
# chdirs to $APPDIR/usr, and then executes the real binary.
# It also sets up software rendering fallback when no GPU is available.
#
# Usage: placed at usr/bin/openidea-launch inside the AppImage.
#        AppRun executes: /usr/bin/openidea-launch
#

# ---- Derive AppDir from $0 ------------------------------------------------------------------
# The wrapper lives at usr/bin/openidea-launch relative to AppDir.
# Walk up two directories to reach AppDir.
SCRIPT_PATH="$(realpath "${BASH_SOURCE[0]}")"
APPDIR="$(dirname "$(dirname "$SCRIPT_PATH")")"

# ---- Set fontconfig path if available -----------------------------------------------------------
if [ -d "$APPDIR/usr/etc/fonts" ]; then
  FONTCONFIG_PATH="$APPDIR/usr/etc/fonts"
  if [ -n "$FONTCONFIG_PATH" ] && [ -z "${XDG_CONFIG_DIRS+x}" ]; then
    XDG_CONFIG_DIRS="$FONTCONFIG_PATH"
  fi
fi

# Export useful paths for GTK/WebKit
export APPDIR
export XDG_DATA_DIRS="${APPDIR}/usr/share:${APPDIR}/usr/share:$XDG_DATA_DIRS:/usr/share"
export XDG_CONFIG_DIRS="${APPDIR}/usr/etc/xdg:${APPDIR}/usr/etc/xdg:$XDG_CONFIG_DIRS:/etc/xdg"

# ---- Software rendering fallback: if no /dev/dri/renderD* exists, force software Mesa ---------
HAS_GPU=""
if [ -e "/dev/dri/renderD64" ] || [ -e "/dev/dri/card0" ]; then
  HAS_GPU="1"
fi

if [ -z "$HAS_GPU" ]; then
  # No hardware rendering available; set environment for software rendering
  export LIBGL_ALWAYS_SOFTWARE="1"
  export MESA_LOADER_DRIVER_OVERRIDE="softpipe"
  export GALLIUM_DRIVER="softpipe"
  echo "No GPU detected – using software rendering fallback (softpipe)."
fi

# ---- Set LD_LIBRARY_PATH to include bundled libs (relative to AppDir) ---------------------------
# The AppDir structure has libs at usr/lib and usr/lib64.
# We need to prepend these so that ldd / runtime resolution works.
export LD_LIBRARY_PATH="${APPDIR}/usr/lib:${APPDIR}/usr/lib64:${LD_LIBRARY_PATH:-}"
export LD_LIBRARY_PATH="${APPDIR}/usr/lib:${LD_LIBRARY_PATH:-}"

# ---- Execute the real OpenIDEA binary ---------------------------------------------------------
# The real binary is at $APPDIR/usr/bin/openidea (the Tauri-built binary)
EXECUTABLE="$APPDIR/usr/bin/openidea"

if [ ! -x "$EXECUTABLE" ]; then
  echo "ERROR: OpenIDEA executable not found at $EXECUTABLE" >&2
  exit 1
fi

# Pass through any arguments
exec "$EXECUTABLE" "$@"
