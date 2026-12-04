#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# setup-conda.sh
# Installs micromamba into /opt/conda from the conda-lock.txt and ensures
# all needed conda packages are available for the Rocky 9.8 / glibc 2.34
# WebKitGTK 4.1 backport build.
###############################################################################

CONDA_ENV_DIR="${CONDA_ENV_DIR:-/opt/conda}"
CONDA_PREFIX="${CONDA_PREFIX:-/opt/conda}"

# ---- Detect architecture --------------------------------------------------------------------
ARCH="$(uname -m)"
case "$ARCH" in
  aarch64|arm64) ARCH="linux-aarch64";;
  x86_64)       ARCH="linux-64";;
  *)            ARCH="linux-64";;
esac

# ---- Resolve micromamba download URL --------------------------------------------------------------------
MICROMAMBA_VERSION="${MICROMAMBA_VERSION:-2.10.0}"
MICROMAMBA_ARCHIVE="micromamba-${MICROMAMBA_VERSION}-0.tar.bz2"
MICROMAMBA_URL="https://micro.mamba.pm/api/micromamba/${ARCH}/${MICROMAMBA_VERSION}/tar.bz2"
MICROMAMBA_SHA256="701f39c06f8e6a670a0e186c8479b9e5c0502a2f0cda6cef65d83bdd2875e8bd"

# Create /opt/conda
mkdir -p "$CONDA_ENV_DIR"
chmod 755 "$CONDA_ENV_DIR"

# Download micromamba if not present
if [ ! -x "$CONDA_ENV_DIR/bin/micromamba" ]; then
  echo "Downloading micromamba v$MICROMAMBA_VERSION for $ARCH ..."
  curl -fsSL "$MICROMAMBA_URL" -o "/tmp/$MICROMAMBA_ARCHIVE"
  echo "$MICROMAMBA_SHA256  /tmp/$MICROMAMBA_ARCHIVE" | sha256sum -c -
  echo "Extracting micromamba ..."
  tar -xjf "/tmp/$MICROMAMBA_ARCHIVE" -C "$CONDA_ENV_DIR" --strip-components=1
  rm -f "/tmp/$MICROMAMBA_ARCHIVE"
fi

export PATH="$CONDA_ENV_DIR/bin:$PATH"

# ---- Create conda environment from lock file if needed --------------------------------------------------------------------
LOCK_FILE="scripts/rocky/conda-lock.txt"

if [ ! -f "$LOCK_FILE" ]; then
  echo "ERROR: conda lock file not found at $LOCK_FILE"
  exit 1
fi

# Check if environment already has the packages
if [ -d "$CONDA_ENV_DIR/envs/rocky98" ]; then
  echo "Conda environment 'rocky98' already exists at $CONDA_ENV_DIR/envs/rocky98"
else
  echo "Creating conda environment 'rocky98' from lock file ..."
  micromamba create -y -n rocky98 -f "$LOCK_FILE"
fi

# Activate the environment
micromamba activate rocky98

# ---- Ensure key packages are installed and have correct paths --------------------------------------------------------------------
echo "Verifying key conda packages ..."
micromamba list -n rocky98 glibc expat zlib webkit2gtk bubblewrap xdg-dbus-proxy pkg-config 2>&1 | head -20

# Set Conda prefix for later scripts
echo "CONDA_PREFIX=$CONDA_PREFIX" >> "$GITHUB_ENV" 2>/dev/null || true
export CONDA_PREFIX="$CONDA_PREFIX"
export PATH="$CONDA_ENV_DIR/bin:$PATH"

echo "setup-conda.sh complete. Conda environment 'rocky98' at $CONDA_ENV_DIR"
echo "Activate with: micromamba activate rocky98"
echo "Or use directly: /opt/conda/bin/micromamba exec -n rocky98 --"
