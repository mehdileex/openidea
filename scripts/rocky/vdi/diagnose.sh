#!/usr/bin/env bash
# On-VDI diagnostic for OpenIDEA's WebKitWebProcess SIGABRT.
#
# Runs the packaged AppImage as the current (unprivileged) user with a crash
# preload, a full GLib/GL debug stream and a process sampler. It writes only
# under the output directory given on the command line and never changes host
# configuration, libraries, SELinux, Citrix or the WebKit sandbox.
#
# Usage:
#   ./diagnose.sh /path/to/openidea-*.AppImage [output-dir]
#
# Then open the project that makes the window go blank, wait ~10 seconds, and
# quit OpenIDEA normally. The run also stops after 15 minutes.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
asset=${1:-}
out=${2:-"$HOME/openidea-vdi-diagnostic-$(date +%Y%m%d-%H%M%S)"}

if [[ -z "$asset" ]]; then
  echo "usage: $0 /path/to/openidea-*.AppImage [output-dir]" >&2
  exit 2
fi
asset=$(realpath -- "$asset")
[[ -f "$asset" ]] || { echo "no such file: $asset" >&2; exit 2; }
[[ -x "$asset" ]] || { echo "make the AppImage executable first: chmod +x '$asset'" >&2; exit 2; }
[[ -f "$here/crash-capture.so" ]] || { echo "crash-capture.so is missing next to this script" >&2; exit 2; }
[[ "$(uname -m)" == x86_64 ]] || { echo "this diagnostic is built for x86_64" >&2; exit 2; }

mkdir -p "$out"
chmod 700 "$out"
out=$(realpath -- "$out")
cd "$out"
: > console.log
exec > >(tee -a console.log) 2>&1

app=
sampler=
cleanup() {
  if [[ -n "$sampler" ]]; then
    kill "$sampler" 2>/dev/null || true
    wait "$sampler" 2>/dev/null || true
  fi
  if [[ -n "$app" ]] && kill -0 "$app" 2>/dev/null; then
    kill -TERM "$app" 2>/dev/null || true
    sleep 3
    kill -KILL "$app" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

echo "OpenIDEA VDI diagnostic"
echo "asset : $asset"
echo "output: $out"
echo
sha256sum "$asset" > appimage.sha256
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
echo "The run stops automatically after ${OPENIDEA_DIAGNOSTIC_TIMEOUT:-900}s."
echo

export OPENIDEA_CRASH_LOG="$out/crash.log"
export LD_PRELOAD="$here/crash-capture.so${LD_PRELOAD:+:$LD_PRELOAD}"
export G_MESSAGES_DEBUG="${G_MESSAGES_DEBUG:-all}"
export LIBGL_DEBUG=verbose
export MESA_DEBUG=1
export RUST_BACKTRACE=1
export APPIMAGE_EXTRACT_AND_RUN="${APPIMAGE_EXTRACT_AND_RUN:-1}"

# Lightweight state samples; useful immediately before an abort.
(
  while true; do
    date -u +%Y-%m-%dT%H:%M:%SZ
    ps -eo pid,ppid,rss,pcpu,comm,args --sort=pid 2>/dev/null \
      | awk 'NR == 1 || /openidea|WebKit|bwrap|xdg-dbus|Xvfb/'
    df -h /dev/shm 2>/dev/null || true
    sleep 5
  done
) > samples.log 2>&1 &
sampler=$!

timeout --signal=TERM --kill-after=20 "${OPENIDEA_DIAGNOSTIC_TIMEOUT:-900}" "$asset" &
app=$!
wait "$app" || true
app=
kill "$sampler" 2>/dev/null || true
wait "$sampler" 2>/dev/null || true
sampler=

echo
echo "Application finished; collecting the remaining evidence."
{
  echo "### finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "### webkit_processes"
  ps -eo pid,ppid,rss,pcpu,comm,args 2>/dev/null | awk 'NR == 1 || /WebKit|openidea|bwrap|xdg-dbus/'
  echo "### crash_log_lines=$(grep -c 'openidea crash-capture' crash.log 2>/dev/null || true)"
  echo "### console_crash_lines=$(grep -c 'openidea crash-capture' console.log 2>/dev/null || true)"
  echo "### renderer_terminations=$(grep -c 'web process terminated unexpectedly' console.log 2>/dev/null || true)"
  echo "### sandbox_disabled=$(grep -Eci 'sandboxing will be disabled|failed to launch (the )?dbus-proxy' console.log 2>/dev/null || true)"
  echo "### size"; du -sh . 2>/dev/null || true
} > summary.txt
cat summary.txt

echo
if [[ "${OPENIDEA_DIAGNOSTIC_NO_TAR:-0}" != 1 ]]; then
  archive="$out.tar.gz"
  tar -czf "$archive" -C "$(dirname "$out")" "$(basename "$out")"
  sha256sum "$archive"
  echo "Attach $archive (it contains paths and logs; review it before sharing)."
else
  echo "Attach the files in $out (review them before sharing)."
fi
