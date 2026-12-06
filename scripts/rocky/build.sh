#!/usr/bin/env bash
set -euo pipefail

cd "${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
root=$PWD
prefix=/opt/openidea-webkit
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
export CARGO_TARGET_DIR="$root/target"
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }-Lnative=$prefix/lib -C link-arg=-Wl,-rpath-link,$prefix/lib"
export LD_LIBRARY_PATH="$prefix/lib"

case "${1:-}" in
  compile)
    config=src-tauri/tauri.rocky.conf.json
    pnpm install --frozen-lockfile
    pnpm exec tauri build --ci --no-bundle --config "$config"
    pnpm exec tauri bundle --bundles deb --config "$config"
    exit
    ;;
  package) ;;
  *)
    echo "Usage: $0 {compile|package}" >&2
    exit 2
    ;;
esac

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
appdir="$work/OpenIDEA.AppDir"
usr="$appdir/usr"
mkdir -p "$usr"
debs=("$CARGO_TARGET_DIR"/release/bundle/deb/*.deb)
[[ ${#debs[@]} == 1 && -f "${debs[0]}" ]]
data=$(ar t "${debs[0]}" | awk '/^data\.tar(\.|$)/ {print}')
[[ -n "$data" ]]
ar p "${debs[0]}" "$data" > "$work/$data"
tar -xf "$work/$data" -C "$appdir"

install -m755 src-tauri/scripts/openidea-launch.sh "$appdir/AppRun"
shopt -s nullglob
desktop_entries=("$usr"/share/applications/*.desktop)
if (( ${#desktop_entries[@]} )); then
  rm -- "${desktop_entries[@]}"
fi
install -Dm644 scripts/rocky/openidea.desktop "$usr/share/applications/openidea.desktop"
ln -s usr/share/applications/openidea.desktop "$appdir/openidea.desktop"
install -m644 src-tauri/icons/128x128.png "$appdir/openidea.png"
ln -sf openidea.png "$appdir/.DirIcon"

install -d "$usr/lib" "$usr/libexec" "$usr/lib/gio/modules" "$usr/lib/dri" \
  "$usr/lib/gstreamer-1.0" "$usr/libexec/gstreamer-1.0" "$usr/share/glib-2.0" \
  "$usr/share/glvnd/egl_vendor.d" "$usr/etc/fonts"
cp -a "$prefix/libexec/webkit2gtk-4.1" "$usr/libexec/"
cp -a "$prefix/lib/webkit2gtk-4.1" "$usr/lib/"
install -Dm644 "$prefix/share/licenses/icu/LICENSE" "$usr/share/licenses/icu/LICENSE"
cp -a /usr/lib64/gio/modules/*.so "$usr/lib/gio/modules/"
cp -a /usr/lib64/gstreamer-1.0/*.so "$usr/lib/gstreamer-1.0/"
cp -L /usr/lib64/dri/swrast_dri.so "$usr/lib/dri/"
cp -L /usr/lib64/libgallium-*.so "$usr/lib/"
for soname in libEGL.so.1 libEGL_mesa.so.0 libGL.so.1 libGLX.so.0 libGLX_mesa.so.0 libGLESv2.so.2; do
  cp -L "/usr/lib64/$soname" "$usr/lib/"
done
cp -L /usr/lib64/libstdc++.so.6 "$usr/lib/"
cp /usr/share/glvnd/egl_vendor.d/50_mesa.json "$usr/share/glvnd/egl_vendor.d/"
cp -a /usr/lib64/gdk-pixbuf-2.0 "$usr/lib/"
cp -a /usr/lib64/gtk-3.0 "$usr/lib/"
gdk-pixbuf-query-loaders-64 | sed 's|"/usr/lib64/gdk-pixbuf-2.0/2.10.0/loaders/|"|' \
  > "$usr/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache"
cat > "$usr/etc/fonts/fonts.conf" <<'FONTS'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
  <dir prefix="relative">../../share/fonts</dir>
  <cachedir prefix="xdg">fontconfig</cachedir>
</fontconfig>
FONTS
cp /usr/libexec/gstreamer-1.0/gst-plugin-scanner "$usr/libexec/gstreamer-1.0/"
cp /usr/bin/{bwrap,xdg-dbus-proxy} "$usr/bin/"
cp -a /usr/share/{fontconfig,fonts,icons} "$usr/share/"
cp -a /usr/share/glib-2.0/schemas "$usr/share/glib-2.0/"
glib-compile-schemas "$usr/share/glib-2.0/schemas"

download() {
  local path=$1 url=$2 checksum=$3
  curl --fail --location --retry 3 -o "$path" "$url"
  echo "$checksum  $path" | sha256sum --check
}
# Rocky's libgcc links _dl_find_object@GLIBC_2.35, which the target may lack.
# Extract only a compatible libgcc from the checksum-pinned original dependency lock.
download "$work/libgcc.conda" \
  https://conda.anaconda.org/conda-forge/linux-64/libgcc-16.2.0-ha9f2e26_7.conda \
  e031634c3a928f9594eba868bc46ef5230d6571a364a0c63215b06c4563bfcea
unzip -p "$work/libgcc.conda" 'pkg-*.tar.zst' | tar --zstd -xOf - lib/libgcc_s.so.1 \
  > "$usr/lib/libgcc_s.so.1"
chmod 755 "$usr/lib/libgcc_s.so.1"
download "$work/appimagetool" \
  https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
  ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0
download "$work/runtime" \
  https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64 \
  617aa77314d57c8b8e4fae9c3f0b35af7b30d5529cb69e98f64f92510ed98a46
chmod +x "$work/appimagetool"
python3 scripts/rocky/collect-deps.py "$appdir"
# Host libraries copied from /usr/lib64 keep their build RPATHs (pulseaudio,
# tracker). They must resolve through the bundle (AppRun's LD_LIBRARY_PATH),
# never through an absolute host path that may be absent or of another release.
while IFS= read -r -d '' elf; do
  rpath=$(patchelf --print-rpath "$elf" 2>/dev/null || true)
  [[ -n "$rpath" ]] || continue
  kept=
  IFS=: read -r -a parts <<<"$rpath"
  for part in "${parts[@]}"; do
    [[ -n "$part" ]] || continue
    case "$part" in
      /*) ;;
      *) kept+="${kept:+:}$part" ;;
    esac
  done
  if [[ "$kept" != "$rpath" ]]; then
    if [[ -n "$kept" ]]; then
      patchelf --set-rpath "$kept" "$elf"
    else
      patchelf --remove-rpath "$elf"
    fi
  fi
done < <(find "$appdir" -type f -print0 | while IFS= read -r -d '' file; do
  [[ "$(head -c 4 "$file")" == $'\x7fELF' ]] && printf '%s\0' "$file"
done)
for loader in "$usr"/lib/gdk-pixbuf-2.0/2.10.0/loaders/*.so; do
  name=${loader##*/}
  if [[ ! -e "$usr/lib/$name" ]]; then
    ln -s "gdk-pixbuf-2.0/2.10.0/loaders/$name" "$usr/lib/$name"
  fi
done
test -x "$appdir/AppRun"

# Prove which source the payload came from. The application cache key cannot
# cover packaging-time scripts, so this manifest is checked against the
# checkout during validation.
mkdir -p "$usr/share/openidea"
commit=$(git rev-parse HEAD)
tree=$(git ls-tree -r HEAD | sha256sum | cut -d ' ' -f 1)
launch=$(sha256sum src-tauri/scripts/openidea-launch.sh | cut -d ' ' -f 1)
dirty=false
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || dirty=true
cat > "$usr/share/openidea/provenance.json" <<EOF
{
  "commit": "$commit",
  "tracked_tree_sha256": "$tree",
  "launch_script_sha256": "$launch",
  "source_dirty": $dirty,
  "built_at_utc": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

output="$root/scripts/release"
mkdir -p "$output"
app_version=$(jq -er .version src-tauri/tauri.conf.json)
asset="openidea-$app_version-rocky.1-x86_64.AppImage"
if [[ ${GITHUB_REF_TYPE:-} == tag ]]; then
  [[ ${GITHUB_REF_NAME:-} == "v$app_version-rocky."* ]]
  asset="openidea-${GITHUB_REF_NAME#v}-x86_64.AppImage"
fi
bash scripts/rocky/generate-sbom.sh "$appdir" "$output" "$asset"
env -u LD_LIBRARY_PATH APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64 \
  "$work/appimagetool" --runtime-file "$work/runtime" "$appdir" "$output/$asset"
cd "$output"
sha256sum "$asset" > "$asset.sha256"
