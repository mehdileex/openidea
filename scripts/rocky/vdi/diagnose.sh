#!/usr/bin/env bash
# On-VDI diagnostic for OpenIDEA's WebKitWebProcess SIGABRT.
#
# Runs the packaged AppImage as the current (unprivileged) user with a crash
# preload, a full GLib/GL debug stream and a process sampler. It writes only
# under the output directory given on the command line and never changes host
# configuration, libraries, SELinux, Citrix or the WebKit sandbox.
#
# Usage:
#   ./diagnose.sh /path/to/openidea-*.AppImage new-output-dir
#
# Then open the project that makes the window go blank, wait ~10 seconds, and
# quit OpenIDEA normally. The run also stops after 15 minutes.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
asset=${1:-}
out=${2:-}
timeout_seconds=${OPENIDEA_DIAGNOSTIC_TIMEOUT:-900}

if [[ $# != 2 || -z "$asset" || -z "$out" ]]; then
  echo "usage: $0 /path/to/openidea-*.AppImage new-output-dir" >&2
  exit 2
fi
[[ $EUID != 0 ]] || { echo "run the diagnostic as the usual desktop user" >&2; exit 2; }
[[ "$timeout_seconds" =~ ^[1-9][0-9]*$ ]] || { echo "invalid diagnostic timeout" >&2; exit 2; }
asset=$(realpath -- "$asset")
[[ -f "$asset" ]] || { echo "no such file: $asset" >&2; exit 2; }
[[ -x "$asset" ]] || { echo "make the AppImage executable first: chmod +x '$asset'" >&2; exit 2; }
[[ -f "$here/crash-capture.so" ]] || { echo "crash-capture.so is missing next to this script" >&2; exit 2; }
[[ "$(uname -m)" == x86_64 ]] || { echo "this diagnostic is built for x86_64" >&2; exit 2; }

# Check one manifest entry for this exact asset before executing any of it.
[[ -r "$asset.sha256" ]] || { echo "copy the matching AppImage .sha256 beside it" >&2; exit 2; }
mapfile -t checksums < "$asset.sha256"
read -r expected filename <<< "${checksums[0]:-}"
[[ ${#checksums[@]} == 1 && "$expected" =~ ^[A-Fa-f0-9]{64}$ &&
   "${filename#\*}" == "$(basename -- "$asset")" ]] ||
  { echo "the SHA-256 manifest must identify this AppImage" >&2; exit 2; }
actual=$(sha256sum -- "$asset")
[[ "${actual%% *}" == "${expected,,}" ]] || { echo "AppImage SHA-256 mismatch" >&2; exit 2; }

umask 077
mkdir -- "$out"
out=$(realpath -- "$out")
cd "$out"
: > console.log
exec > >(tee -a console.log) 2>&1

app=
sampler=
work=
cleanup() {
  if [[ -n "$sampler" ]]; then
    kill "$sampler" 2>/dev/null || true
    wait "$sampler" 2>/dev/null || true
  fi
  if [[ -n "$app" ]] && kill -0 "$app" 2>/dev/null; then
    kill -TERM "$app" 2>/dev/null || true
    wait "$app" 2>/dev/null || true
  fi
  [[ -z "$work" ]] || rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "OpenIDEA VDI diagnostic"
echo "asset : $asset"
echo "output: $out"
echo
printf '%s\n' "$actual" > appimage.sha256
cat appimage.sha256

{
  echo "### collected_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "### uname"; uname -a
  echo "### os"; cat /etc/os-release 2>/dev/null || true
  echo "### libc"; getconf GNU_LIBC_VERSION 2>/dev/null; ldd --version 2>/dev/null | head -1
  echo "### cpu"; nproc; echo "### memory"; free -m 2>/dev/null || true
  echo "### disk"; df -h / /tmp /dev/shm "$out" 2>/dev/null || df -h
  echo "### inodes"; df -i / /tmp /dev/shm 2>/dev/null || true
  echo "### session"; echo "DISPLAY=${DISPLAY:-} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-} XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-} XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-}"
  echo "### identity"; id
  echo "### limits"; ulimit -a
  echo "### dri"; ls -l /dev/dri 2>/dev/null || echo "no /dev/dri"
  echo "### fuse"; ls -l /dev/fuse 2>/dev/null || true
  echo "### mounts"; mount 2>/dev/null | grep -E ' /dev/shm | on /tmp | on /home|type nfs|type cifs' || true
  echo "### sysctl"
  for key in fs.inotify.max_user_watches fs.inotify.max_user_instances vm.overcommit_memory user.max_user_namespaces kernel.core_pattern; do
    printf '%s = ' "$key"; cat "/proc/sys/${key//./\/}" 2>/dev/null || echo "?"
  done
  echo "### cgroup"; cat /proc/self/cgroup 2>/dev/null || true
  for file in /sys/fs/cgroup/memory.max /sys/fs/cgroup/memory.current /sys/fs/cgroup/pids.max /sys/fs/cgroup/cpu.max; do
    [[ -r "$file" ]] && printf '%s = %s\n' "$file" "$(cat "$file")"
  done
  echo "### mesa"; rpm -q mesa-dri-drivers mesa-libGL gtk3 glib2 2>/dev/null || true
  echo "### shm"; df -h /dev/shm 2>/dev/null || true
  echo "### environment (selected)"
  env | grep -E '^(LD_PRELOAD|LD_LIBRARY_PATH|LIBGL_|GALLIUM_|MESA_|WEBKIT_|GTK_|GDK_|GIO_|DISPLAY|XDG_|LANG|LC_)' | sort || true
} > environment.txt 2>&1

if command -v glxinfo >/dev/null 2>&1; then
  glxinfo -B > glxinfo.txt 2>&1 || true
fi

echo "Starting the AppImage; open the project that crashes, then quit normally."
echo "The run stops automatically after ${timeout_seconds}s."
echo

# AppRun and the renderer both see this private extraction. The shim lives
# beside the bundled libraries, which WebKit already mounts read-only.
work=$(mktemp -d "$out/runtime.XXXXXX")
(cd "$work" && "$asset" --appimage-extract > "$out/extract.log")
appdir="$work/squashfs-root"
install -m644 "$here/crash-capture.so" "$appdir/usr/lib/openidea-crash-capture.so"
export XDG_CONFIG_HOME="$work/profile/config"
export XDG_DATA_HOME="$work/profile/data"
export XDG_CACHE_HOME="$work/profile/cache"
export XDG_STATE_HOME="$work/profile/state"
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME"
timeout --signal=TERM --kill-after=20 "$timeout_seconds" env \
  LD_LIBRARY_PATH="$appdir/usr/lib" LD_PRELOAD="openidea-crash-capture.so${LD_PRELOAD:+:$LD_PRELOAD}" \
  G_MESSAGES_DEBUG="${G_MESSAGES_DEBUG:-all}" LIBGL_DEBUG=verbose MESA_DEBUG=1 RUST_BACKTRACE=1 \
  "$appdir/AppRun" > "$out/application.log" 2>&1 &
app=$!

# Lightweight state samples; useful immediately before an abort.
(
  while true; do
    date -u +%Y-%m-%dT%H:%M:%SZ
    ps -eo pid,ppid,rss,pcpu,comm --sort=pid 2>/dev/null |
      awk -v root="$app" '
        NR == 1 { print; next }
        { parent[$1] = $2; row[$1] = $0 }
        END {
          for (pid in row) {
            for (p = pid; p > 1; p = parent[p]) {
              if (p == root) { print row[pid]; break }
            }
          }
        }
      '
    df -h /dev/shm 2>/dev/null || true
    sleep 5
  done
) > samples.log 2>&1 &
sampler=$!

app_status=0
wait "$app" || app_status=$?
app=
kill "$sampler" 2>/dev/null || true
wait "$sampler" 2>/dev/null || true
sampler=

echo
echo "Application finished; collecting the remaining evidence."
if ! grep -q 'crash-capture ready: WebKitWebProcess' application.log; then
  echo "The renderer did not confirm the crash shim. See application.log."
fi
rm -rf -- "$work"
work=
{
  echo "### finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "### app_exit_status=$app_status"
  for pattern in 'crash-capture ready' '^=== openidea crash-capture ===' 'web process terminated unexpectedly' 'sandboxing will be disabled|failed to .*dbus-proxy'; do
    printf '### %s: ' "$pattern"
    grep -Eci "$pattern" application.log || true
  done
  echo "### size"; du -sh . 2>/dev/null || true
} > summary.txt
cat summary.txt

echo
if [[ "${OPENIDEA_DIAGNOSTIC_NO_TAR:-0}" != 1 ]]; then
  archive="$out/diagnostic.tar.gz"
  tar -czf "$archive" --exclude=./diagnostic.tar.gz --exclude=./console.log -C "$out" .
  sha256sum "$archive"
  echo "Attach $archive (it contains paths and logs; review it before sharing)."
else
  echo "Attach the files in $out (review them before sharing)."
fi
