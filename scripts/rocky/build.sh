#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
root=$PWD
prefix=/opt/openidea-webkit
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
export CARGO_TARGET_DIR="$root/target"
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }-C link-arg=-Wl,-rpath-link,$prefix/lib"
export LD_LIBRARY_PATH="$prefix/lib"

config=src-tauri/tauri.rocky.conf.json
pnpm install --frozen-lockfile
pnpm exec tauri build --ci --no-bundle --config "$config"
pnpm exec tauri bundle --bundles deb --config "$config"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
appdir="$work/OpenIDEA.AppDir"
usr="$appdir/usr"
mkdir -p "$usr"
debs=("$CARGO_TARGET_DIR"/release/bundle/deb/*.deb)
[[ ${#debs[@]} == 1 && -f "${debs[0]}" ]]
data=$(ar t "${debs[0]}" | awk '/^data\.tar(\.|$)/ {print}')
[[ -n "$data" ]]
ar p "${debs[0]}" "$data" | tar -xf - -C "$appdir"

install -m755 src-tauri/scripts/openidea-launch.sh "$appdir/AppRun"
install -m644 scripts/rocky/openidea.desktop "$appdir/openidea.desktop"
install -m644 src-tauri/icons/128x128.png "$appdir/openidea.png"
ln -sf openidea.png "$appdir/.DirIcon"

install -d "$usr/lib" "$usr/libexec" "$usr/lib/gio/modules" "$usr/lib/dri" \
  "$usr/lib/gstreamer-1.0" "$usr/libexec/gstreamer-1.0" "$usr/share/glib-2.0"
cp -a "$prefix/libexec/webkit2gtk-4.1" "$usr/libexec/"
cp -a "$prefix/lib/webkit2gtk-4.1" "$usr/lib/"
cp -a /usr/lib64/gio/modules/*.so "$usr/lib/gio/modules/"
cp -a /usr/lib64/gstreamer-1.0/*.so "$usr/lib/gstreamer-1.0/"
cp -L /usr/lib64/dri/swrast_dri.so "$usr/lib/dri/"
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
download "$work/linuxdeploy" \
  https://github.com/tauri-apps/binary-releases/releases/download/linuxdeploy-07333c6/linuxdeploy-x86_64.AppImage \
  36a2d7e274d12e1050d0e9ecfe11d339ed54720b2bec464c286d53f8b07f5c62
download "$work/appimagetool" \
  https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-x86_64.AppImage \
  ed4ce84f0d9caff66f50bcca6ff6f35aae54ce8135408b3fa33abfc3cb384eb0
download "$work/runtime" \
  https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64 \
  617aa77314d57c8b8e4fae9c3f0b35af7b30d5529cb69e98f64f92510ed98a46
chmod +x "$work/linuxdeploy" "$work/appimagetool"

args=(--appdir "$appdir" --executable "$usr/bin/openidea")
while IFS= read -r -d '' path; do
  if readelf -h "$path" >/dev/null 2>&1; then
    args+=(--library "$path")
  fi
done < <(find "$usr/lib" "$usr/libexec" "$usr/bin" -type f -print0)
for path in /usr/lib64/lib{GLX_mesa,EGL_mesa,GLX,EGL,GLESv2}.so.0 /usr/lib64/libGLESv2.so.2; do
  [[ ! -f "$path" ]] || args+=(--library "$path")
done
APPIMAGE_EXTRACT_AND_RUN=1 "$work/linuxdeploy" "${args[@]}"

# linuxdeploy assumes the system can supply these. Ship the Rocky-built pair
# explicitly and let the loader in the validation job check all version needs.
cp -L /usr/lib64/libstdc++.so.6 /usr/lib64/libgcc_s.so.1 "$usr/lib/"
test -x "$appdir/AppRun"

output="$root/scripts/release"
mkdir -p "$output"
app_version=$(jq -er .version src-tauri/tauri.conf.json)
asset="openidea-$app_version-rocky.1-x86_64.AppImage"
if [[ ${GITHUB_REF_TYPE:-} == tag ]]; then
  [[ ${GITHUB_REF_NAME:-} == "v$app_version-rocky."* ]]
  asset="openidea-${GITHUB_REF_NAME#v}-x86_64.AppImage"
fi
env -u LD_LIBRARY_PATH APPIMAGE_EXTRACT_AND_RUN=1 ARCH=x86_64 \
  "$work/appimagetool" --runtime-file "$work/runtime" "$appdir" "$output/$asset"
cd "$output"
sha256sum "$asset" > "$asset.sha256"
