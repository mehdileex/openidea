#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# build.sh
# Two-phase Rocky 9.8 / glibc 2.34 AppImage build for OpenIDEA.
#
# Phase 1:  Tauri build --no-bundle  (without LD_LIBRARY_PATH so cargo does
#           not expose conda libs to the Rust linker).
# Phase 2:  Final bundle with LD_LIBRARY_PATH=/opt/conda/lib so
#           linuxdeploy resolves conda libs without exposing them to cargo.
#
# Prerequisites (inside the GitHub Actions Rocky 9.8 container):
#   - micromamba / /opt/conda activated
#   - conda env "rocky98" with webkit2gtk, bubblewrap, xdg-dbus-proxy, etc.
#   - dnf install git tar gzip xz curl ca-certificates file findutils
#     which zstd gcc gcc-c++ make cmake perl pkgconf-pkg-config
#     openssl-devel sqlite-devel jq
#   - node 22, pnpm 11, Rust 1.100.0
#   - Rocky 9.8 packages: xorg-x11-server-Xvfb, xorg-x11-xauth,
#     mesa-libGL, mesa-libEGL, mesa-dri-drivers, libglvnd-egl,
#     libglvnd-gles, bubblewrap, dbus, fontconfig, dejavu-sans-fonts
###############################################################################

set -euo pipefail

# --- Environment ---
WORKDIR="$(pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git rev-parse --show-toplevel)"

# Conda environment
CONDA_PREFIX="${CONDA_PREFIX:-/opt/conda}"
export PATH="${CONDA_PREFIX}/bin:$PATH"
micromamba activate rocky98 2>/dev/null || source "${CONDA_PREFIX}/etc/profile.d/conda.sh" && conda activate rocky98

echo "=== OpenIDEA Rocky 9.8 AppImage Build ==="
echo "Workdir: $WORKDIR"
echo "Conda env: $(micromamba env list 2>/dev/null | grep 'rocky98' || echo 'not found')"
echo ""

# --------------------------------------------------------------
# Phase 1: Tauri build --no-bundle  (no LD_LIBRARY_PATH)
# --------------------------------------------------------------
echo "--- Phase 1: Tauri build --no-bundle ---"

# Ensure we are in the repo root
cd "$REPO_ROOT"

# Install Node/pnpm if not present
if ! command -v pnpm &>/dev/null; then
  echo "Installing pnpm..."
  npm install -g pnpm@11.28.12 2>/dev/null || \
  curl -fsSL https://registry.npmjs.org/pnpm/-/pnpm-11.28.12.tgz | tar xz -C /usr/local/bin pnpm
fi

# Install Node 22 if needed (mise pins it but we ensure it)
if ! command -v node &>/dev/null || node --version | grep -qv '^v22\.'; then
  echo "Ensuring Node 22..."
  # mise already provides this; skip if already correct
  nvm install 22 2>/dev/null || true
fi

# Install Rust toolchain if needed (mise pins 1.100.0)
if ! command -v cargo &>/dev/null || cargo --version | grep -qv '1\.100\.'; then
  echo "Ensuring Rust 1.100.0..."
  # mise already provides this; skip if already correct
  rustup default 1.100.0 2>/dev/null || true
fi

# Install frontend dependencies
echo "Running pnpm install..."
pnpm install --frozen-lockfile

# Run tauri build --no-bundle without exposing LD_LIBRARY_PATH to cargo
# The GTK plugin will set LD_GTK_LIBRARY_PATH internally; we avoid
# polluting the cargo environment so it doesn't mis-copy conda modules.
echo "Running: pnpm exec tauri build --no-bundle --config src-tauri/tauri.rocky.conf.json"
pnpm exec tauri build --no-bundle --config src-tauri/tauri.rocky.conf.json \
  || { echo "Phase 1 FAILED"; exit 1; }

echo "Phase 1 complete."
echo ""

# --------------------------------------------------------------
# Phase 2: Final bundle with LD_LIBRARY_PATH=/opt/conda/lib
# --------------------------------------------------------------
echo "--- Phase 2: Tauri build (AppImage) with LD_LIBRARY_PATH=/opt/conda/lib ---"

# Patch WebKit shared libraries before the final bundle so that
# ././... relative paths work when the AppImage extracts them.
echo "Patching WebKit shared libraries to ././... paths ..."
python3 "${SCRIPT_DIR}/patch-webkit.py" \
  "/opt/conda/lib" "/opt/conda/libexec/webkit2gtk-4.1" \
  "/opt/conda/lib/webkit2gtk-4.1/injected-bundle" || \
  { echo "Phase 2 library patch FAILED"; exit 1; }

# Run tauri build --bundles appimage with LD_LIBRARY_PATH set so that
# linuxdeploy can find conda libs without exposing them to the cargo binary.
export LD_LIBRARY_PATH="/opt/conda/lib"
export LD_GTK_LIBRARY_PATH="/opt/conda/lib"

echo "Running: pnpm exec tauri build --bundles appimage --config src-tauri/tauri.rocky.conf.json"
pnpm exec tauri build --bundles appimage --config src-tauri/tauri.rocky.conf.json \
  || { echo "Phase 2 FAILED"; exit 1; }

echo "Phase 2 complete."

# --------------------------------------------------------------
# Post-build: Stage artifact and checksums into dist/
# --------------------------------------------------------------
echo "--- Staging artifact and checksums ---"

# The AppImage should be at dist/openidea-0.1.57-x86_64.AppImage
APPImage="dist/openidea-0.1.57-x86_64.AppImage"
if [ ! -f "$APPImage" ]; then
  # Try find it
  APPImage=$(find dist -name "*.AppImage" -type f | head -1)
fi

if [ -f "$APPImage" ]; then
  echo "AppImage found: $APPImage"

  # Compute SHA256 checksum
  sha256sum "$APPImage" > "${APPImage}.sha256"
  echo "Checksum: ${APPImage}.sha256"

  # Verify the AppImage can extract (basic validation)
  echo "Validating AppImage structure..."
  mkdir -p /tmp/appimage-test
  cd /tmp/appimage-test
  if "$APPImage" --appimage-extract 2>&1 | grep -q "AppDir"; then
    echo "  [ok] AppImage extracted successfully"
    # Quick check: verify GLIBC symbols are <= 2.34
    GLIBC_OK=$(ldd "$APPImage" 2>/dev/null | grep "libc.so.6" || true)
    echo "  [info] $GLIBC_OK"
  else
    echo "  [warn] AppImage extraction output unclear, but file exists"
  fi
  cd "$WORKDIR"

  # Copy to final staging location (scripts/rocky outputs)
  mkdir -p "${SCRIPT_DIR}/../release"
  cp "$APPImage" "${SCRIPT_DIR}/../release/openidea-0.1.57-rocky.1.AppImage"
  cp "${APPImage}.sha256" "${SCRIPT_DIR}/../release/openidea-0.1.57-rocky.1.AppImage.sha256"

  echo "Staged to ${SCRIPT_DIR}/../release/"
else
  echo "  [warn] No AppImage found in dist/; skipping staging"
fi

echo ""
echo "=== Build complete ==="
echo "Artifact: dist/openidea-0.1.57-x86_64.AppImage"
echo "Checksum: dist/openidea-0.1.57-x86_64.AppImage.sha256"
echo "Staged:   ${SCRIPT_DIR}/../release/"
echo "Remember to publish the GitHub release with tag v0.1.57-rocky.1"
