# OpenIDEA on-VDI crash diagnostic

This directory is packaged as a small artifact next to the Rocky 9.8 release
candidate. It captures evidence for the `WebKitWebProcess` SIGABRT on a Citrix
VDI **without changing the host**: the AppImage, its libraries and its WebKit
sandbox stay exactly as shipped.

It is not a fix and it does not weaken security. Run it only when the normal
AppImage still makes the window go blank after opening a project.

## What it collects

- `environment.txt`: OS/glibc, CPU/RAM, disk and inode usage (including
  `/dev/shm`), limits, cgroup memory/PIDs, `/dev/dri`, FUSE, NFS/CIFS mounts,
  inotify limits, overcommit, core pattern, session and selected environment.
- `console.log`: the application's full stdout/stderr, including
  `G_MESSAGES_DEBUG=all`, Mesa/GL debug and Rust backtraces.
- `crash.log` and the matching console section: for SIGABRT/SIGSEGV/SIGBUS and
  related signals, a header (signal, PID/TID, fault address), a backtrace with
  module and offset (works for stripped libraries), `/proc/self/status`,
  `/proc/self/limits` and `/proc/self/maps`. The handler then re-raises so a
  core dump still happens.
- `samples.log`: process tree, RSS/CPU and `/dev/shm` usage every 5 seconds.
- `summary.txt`, `appimage.sha256`, optional `glxinfo.txt`.

The preload is inherited by WebKit's bubblewrap-sandboxed web process; inherited
stderr is writable inside the sandbox.

## Use on the VDI

1. Copy the artifact directory and the AppImage to a normal user-writable place.
2. In a terminal in a graphical session:

   ```sh
   chmod +x diagnose.sh
   ./diagnose.sh /path/to/openidea-<version>-rocky.1-x86_64.AppImage
   ```

3. Open the project that makes the WebKit renderer crash. Wait about 10 seconds
   after the window goes blank, then quit OpenIDEA normally. The run stops by
   itself after 15 minutes; set `OPENIDEA_DIAGNOSTIC_TIMEOUT=1800` to extend it.
4. Send back the printed `openidea-vdi-diagnostic-*.tar.gz`. Review it first:
   it contains local paths, a process list and environment variables. It does
   not contain file contents from the project.

If the VDI's disk is nearly full, set `OPENIDEA_DIAGNOSTIC_NO_TAR=1` to keep the
directory uncompressed, and delete old `samples.log`/`console.log` afterwards.

## Safety

- Runs as the invoking unprivileged user; does not use `sudo`.
- Writes only under the chosen output directory.
- Does not set `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS` or disable seccomp,
  bubblewrap or user namespaces.
- Does not modify system libraries, Citrix, GPU drivers, SELinux, sysctl or TLS.
- Does not send anything over the network.

## Build

`crash-capture.so` is compiled in the Rocky 9.8 CI container:

```sh
gcc -O2 -g -fPIC -shared -fno-omit-frame-pointer \
  -o crash-capture.so crash-capture.c
```

It is x86_64 EL9 code; do not use it on other architectures.
