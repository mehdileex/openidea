# OpenIDEA on-VDI renderer diagnostic

Use this kit if the Rocky Linux 9.8 x86_64 AppImage goes blank after opening a
project. Run it from a terminal in the same Citrix desktop session where the
failure occurs, as your usual user. Close any running OpenIDEA windows using
the app's Exit action first.

1. Keep `openidea-vdi-diagnostic.tar.gz` beside its `.sha256` file. Keep the
   AppImage beside its own `.sha256` file.
2. Verify the kit and start the diagnostic. Replace the AppImage filename
   with the filename from the same GitHub Actions run as the kit.

   ```sh
   sha256sum -c openidea-vdi-diagnostic.tar.gz.sha256
   tar -xzf openidea-vdi-diagnostic.tar.gz
   app="$PWD/openidea-0.1.58-rocky.1-x86_64.AppImage"
   sha256sum -c "$(basename "$app").sha256"
   chmod +x "$app"
   bash openidea-vdi-diagnostic/diagnose.sh "$app" "$PWD/openidea-vdi-$(date +%Y%m%d-%H%M%S)"
   ```

3. Open a small project that reproduces the problem. Wait 10 seconds after
   the blank window appears and quit OpenIDEA. The command stops after 15
   minutes. Set `OPENIDEA_DIAGNOSTIC_TIMEOUT=1800` to allow 30 minutes.
4. Review the evidence and return `diagnostic.tar.gz` from the output
   directory. The logs can contain local paths, mount information, and
   session details. Set `OPENIDEA_DIAGNOSTIC_NO_TAR=1` to keep only the
   individual files.

The kit checks the AppImage's SHA-256 before execution. It creates a private
extraction and a fresh profile under the output directory, then removes the
extraction and profile on exit. The diagnostic shim sits beside the extracted
libraries so it is visible to the WebKit renderer with its normal bubblewrap
sandbox. The original AppImage and desktop profile remain in place.

`application.log` contains GLib and Mesa messages and the renderer's
`crash-capture ready` marker. If WebKit receives an observed fatal signal,
the shim writes the signal, instruction pointer, process maps and limits.
It then attempts a backtrace and re-raises the signal. Unwinding is
best-effort. The instruction pointer and maps are written first so they can
still be matched to the WebKit symbol artifact if unwinding fails.

`environment.txt` records the host, session, limits, cgroups, shared memory,
GPU devices, and mount information. `samples.log` records the application's
process tree and resource use. `summary.txt` records the exit status and
whether the renderer confirmed the shim. The script only reads host settings
and uses the app's regular project-open flow.
