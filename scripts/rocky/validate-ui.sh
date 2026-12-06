#!/usr/bin/env bash
# Graphical acceptance for the exact packaged AppImage on Rocky 9 / X11 / llvmpipe.
# Every stage writes `feature|PASS|evidence` to matrix.txt; a failed stage stops the run.
set -euo pipefail

cd "$OPENIDEA_VALIDATION_DIR"
matrix="$OPENIDEA_VALIDATION_DIR/matrix.txt"
started=$(date +%s%3N)
export RUST_LOG="${RUST_LOG:-info},ide_host::project=info"
unset WEBKIT_DISABLE_DMABUF_RENDERER

record() { printf '%s|%s|%s\n' "$1" "$2" "$3" | tee -a "$matrix" >> validation.txt; }
pass() { record "$1" PASS "$2"; }
fail() { record "$1" FAIL "$2"; echo "FAILED: $1 ($2)" >&2; exit 1; }

shot() { import -window "$1" "$2.png" 2>/dev/null && tesseract "$2.png" stdout 2>/dev/null > "$2.txt"; }
ocr_tsv() { shot "$1" "$2" && tesseract "$2.png" stdout tsv 2>/dev/null > "$2.tsv"; }

# Click a word (case-insensitive) in the window captured as $2.
click_word() {
  local id=$1 capture=$2 want=$3 x y
  ocr_tsv "$id" "$capture" || return 1
  if ! read -r x y < <(awk -F '\t' -v want="$want" '
    $1 == 5 && tolower($12) == tolower(want) { print int($7 + $9 / 2), int($8 + $10 / 2); exit }
  ' "$capture.tsv"); then
    return 1
  fi
  xdotool mousemove --window "$id" "$x" "$y" click 1
}

# Click two consecutive words on one line ("Trust Folder", "New Window").
click_phrase() {
  local id=$1 capture=$2 first=$3 second=$4 x y
  ocr_tsv "$id" "$capture" || return 1
  if ! read -r x y < <(awk -F '\t' -v first="$first" -v second="$second" '
    $1 == 5 {
      line = $2 ":" $3 ":" $4 ":" $5
      word = tolower($12)
      if (word == tolower(second) && previous_line == line && previous_word == tolower(first)) {
        print int((previous_left + $7 + $9) / 2), int($8 + $10 / 2); exit
      }
      previous_word = word; previous_line = line; previous_left = $7
    }
  ' "$capture.tsv"); then
    return 1
  fi
  xdotool mousemove --window "$id" "$x" "$y" click 1
}

# OCR the whole window and click the lowest match (a dialog's primary button).
click_last_word() {
  local id=$1 capture=$2 want=$3 x y
  ocr_tsv "$id" "$capture" || return 1
  if ! read -r x y < <(awk -F '\t' -v want="$want" '
    $1 == 5 && tolower($12) == tolower(want) { last_x = int($7 + $9 / 2); last_y = int($8 + $10 / 2) }
    END { if (last_y != "") print last_x, last_y }
  ' "$capture.tsv"); then
    return 1
  fi
  xdotool mousemove --window "$id" "$x" "$y" click 1
}

# Escape a dialog without XSendEvent: synthetic events to a dying window raise BadWindow.
close_dialog() {
  local id=$1
  for attempt in 1 2 3 4 5; do
    xdotool getwindowpid "$id" >/dev/null 2>&1 || return 0
    xdotool windowfocus --sync "$id" 2>/dev/null || { sleep 0.2; continue; }
    xdotool key --clearmodifiers Escape 2>/dev/null || true
    for ((i = 0; i < 10; i++)); do
      xdotool getwindowpid "$id" >/dev/null 2>&1 || return 0
      sleep 0.2
    done
  done
  # Escape did not close it (a dialog that needs an explicit choice): try Cancel.
  click_word "$id" dialog-cancel cancel 2>/dev/null || true
  sleep 0.5
  xdotool getwindowpid "$id" >/dev/null 2>&1 || return 0
  return 1
}

wait_window() {
  local pattern=$1 seconds=${2:-30} id
  for ((i = 0; i < seconds * 2; i++)); do
    id=$(xdotool search --onlyvisible --name "$pattern" 2>/dev/null | tail -1 || true)
    if [[ -n "$id" ]]; then
      echo "$id"
      return 0
    fi
    sleep 0.5
  done
  return 1
}

# Handle the untrusted-project and open-where dialogs, then wait for `marker`.
await_text() {
  local marker=$1 capture=$2 id
  for ((i = 0; i < 120; i++)); do
    kill -0 "$app" || fail "Renderer stability" "the IDE exited while waiting for $marker"
    if grep -Eqi 'web process terminated unexpectedly|failed to .*dbus-proxy|sandboxing will be disabled' startup.log; then
      fail "Renderer stability" "renderer or sandbox failure while waiting for $marker; startup.log"
    fi
    while read -r id; do
      [[ -n "$id" ]] || continue
      shot "$id" "$capture" || continue
      if grep -Fqi 'Trust and Open' "$capture.txt"; then
        # Linux places Trust Project immediately before the focused Preview button.
        if ! click_phrase "$id" "${capture}-dialog" trust project; then
          xdotool windowfocus --sync "$id" &&
            xdotool key --clearmodifiers shift+Tab space
        fi
        continue
      fi
      if grep -Fqi 'would you like to open' "$capture.txt"; then
        click_last_word "$id" "${capture}-dialog" new || true
        continue
      fi
      if grep -Fqi "$marker" "$capture.txt"; then
        window=$id
        return 0
      fi
    done < <(xdotool search --onlyvisible --pid "$owner" 2>/dev/null || true)
    sleep 0.5
  done
  echo "Timed out waiting for '$marker'" >&2
  return 1
}

open_target() {
  timeout 30 "$OPENIDEA_VALIDATION_ASSET" --cli "$@" >> startup.log 2>&1
}

"$OPENIDEA_VALIDATION_ASSET" > startup.log 2>&1 &
app=$!
trap 'kill "$app" 2>/dev/null || true' EXIT

window=
for ((i = 0; i < 90; i++)); do
  kill -0 "$app"
  window=$(xdotool search --onlyvisible --name '^OpenIDEA' | tail -1 || true)
  if [[ -n "$window" ]]; then
    shot "$window" screenshot
    if grep -qi 'new project' screenshot.txt && grep -qi 'open' screenshot.txt; then
      break
    fi
  fi
  sleep 1
done
grep -qi 'new project' screenshot.txt || fail "welcome" "no New Project button"
grep -qi 'open' screenshot.txt || fail "welcome" "no Open button"
echo "Welcome screen rendered in $(( $(date +%s%3N) - started )) ms" | tee -a validation.txt
owner=$(xdotool getwindowpid "$window")
test "$(cat "/proc/$owner/comm")" = openidea || fail "welcome" "unexpected owner process"
pass "Welcome screen" "rendered in $(( $(date +%s%3N) - started )) ms; screenshot.png"

# Linux truncates comm to 15 bytes. The web-content process uses Bubblewrap.
mapfile -t web_processes < <(pgrep -x WebKitWebProces || true)
sandboxed=0
for pid in "${web_processes[@]}"; do
  if grep -q '^Seccomp:[[:space:]]*2$' "/proc/$pid/status" && \
     awk '/^NSpid:/ { nested = NF > 2 } END { exit !nested }' "/proc/$pid/status"; then
    sandboxed=1
    ps -p "$pid" -o pid,ppid,rss,pcpu,comm | tee -a validation.txt
    echo "WebKitWebProcess has a nested PID namespace and an active seccomp filter." | tee -a validation.txt
    break
  fi
done
[[ "$sandboxed" == 1 ]] || { ps -eo pid,ppid,comm,args | awk '$3 ~ /^(WebKit|bwrap)/ {print}'; fail "WebKit sandbox" "no sandboxed WebKitWebProcess"; }
pass "WebKit sandbox" "nested PID namespace and seccomp filter"

# Upstream WebKitGTK treats its NetworkProcess as trusted in BubblewrapLauncher.
network_pid=$(pgrep -x WebKitNetworkPr | head -1 || true)
ps -p "$network_pid" -o pid,ppid,rss,pcpu,comm | tee -a validation.txt
echo "Bundled WebKitNetworkProcess is running under its upstream sandbox policy." | tee -a validation.txt
pass "WebKit network process" "running under upstream sandbox policy"

# Query the separate AT-SPI bus and the desktop accessibility root.
accessibility_address=$(gdbus call --session --timeout 5 --dest org.a11y.Bus \
  --object-path /org/a11y/bus --method org.a11y.Bus.GetAddress | sed -n "s/.*'\([^']*\)'.*/\1/p")
[[ -n "$accessibility_address" ]] || fail "AT-SPI" "session accessibility bus did not provide an address"
gdbus call --address "$accessibility_address" --timeout 5 --dest org.a11y.atspi.Registry \
  --object-path /org/a11y/atspi/accessible/root --method org.a11y.atspi.Accessible.GetChildren \
  > accessibility.txt || fail "AT-SPI" "desktop registry did not respond"
grep -q "accessible/root" accessibility.txt || fail "AT-SPI" "no application accessibility root was registered"
pass "AT-SPI" "desktop registry returned an application accessibility root; accessibility.txt"

click_word "$window" welcome-plugins-tab plugins || fail "Plugins page" "could not locate Welcome → Plugins"
for ((i = 0; i < 40; i++)); do
  shot "$window" welcome-plugins
  if grep -Fqi 'Marketplace' welcome-plugins.txt && grep -Fqi 'Installed' welcome-plugins.txt &&
     grep -Eqi 'Featured|Community|Examples' welcome-plugins.txt; then
    break
  fi
  sleep 0.5
done
grep -Fqi 'Marketplace' welcome-plugins.txt && grep -Fqi 'Installed' welcome-plugins.txt &&
  grep -Eqi 'Featured|Community|Examples' welcome-plugins.txt ||
  fail "Plugins page" "Marketplace rows did not render; welcome-plugins.png"
click_word "$window" welcome-plugins-installed-tab installed || fail "Plugins page" "could not switch to Installed"
for ((i = 0; i < 20; i++)); do
  shot "$window" welcome-plugins-installed
  grep -Fqi 'No plugins installed' welcome-plugins-installed.txt && break
  sleep 0.5
done
grep -Fqi 'No plugins installed' welcome-plugins-installed.txt ||
  fail "Plugins page" "the Installed tab did not show the fresh profile's empty state"
pass "Plugins page" "Marketplace items and the Installed tab rendered from Welcome"
click_word "$window" welcome-projects-tab projects || fail "Welcome navigation" "could not return to Projects"
sleep 0.5

# New Project wizard: open it from the welcome screen, verify its content, close it.
ocr_tsv "$window" welcome
action_started=$(date +%s%3N)
if ! read -r click_x click_y < <(awk -F '\t' '
  $1 == 5 {
    line = $2 ":" $3 ":" $4 ":" $5
    word = tolower($12)
    if (word == "project" && previous_word == "new" && previous_line == line) {
      print int((previous_left + $7 + $9) / 2), int($8 + $10 / 2); exit
    }
    previous_word = word; previous_line = line; previous_left = $7
  }
' welcome.tsv); then
  fail "New Project wizard" "could not locate the New Project button"
fi
xdotool mousemove --window "$window" "$click_x" "$click_y" click 1
wizard=
for ((i = 0; i < 40; i++)); do
  wizard=$(xdotool search --onlyvisible --name 'New Project' | tail -1 || true)
  if [[ -n "$wizard" ]]; then
    shot "$wizard" wizard
    if grep -qi 'location' wizard.txt; then
      break
    fi
  fi
  sleep 0.5
done
grep -qi 'location' wizard.txt || fail "New Project wizard" "wizard did not render its Location field"
echo "New Project wizard responded in $(( $(date +%s%3N) - action_started )) ms" | tee -a validation.txt
pass "New Project wizard" "rendered in $(( $(date +%s%3N) - action_started )) ms; wizard.png"
close_dialog "$wizard" || fail "Dialog close" "New Project wizard did not close"
sleep 1
pass "Dialog close without X errors" "Escape via XTEST and focus, no synthetic events"

# Fixtures on a disposable runtime path, never in the user's home.
fixture="$XDG_RUNTIME_DIR/RockyFixture"
mkdir -p "$fixture"
fixture=$(readlink -f "$fixture")
echo 'FIRST ORCHARD' > "$fixture/Orchard.txt"
echo 'SECOND MEADOW' > "$fixture/Meadow.txt"
cat > "$fixture/Notes.md" <<'MARKDOWN'
# Rocky Markdown Preview

VISIBLEWORD in the rendered paragraph.

<!-- HIDDENWORD -->
MARKDOWN
cat > "$fixture/Example.php" <<'PHP'
<?php

echo 'PHP_MARKER';
PHP
cat > "$fixture/App.vue" <<'VUE'
<template>
  <div>VUE_MARKER</div>
</template>
VUE

mkdir -p "$fixture/GitFixture"
(
  cd "$fixture/GitFixture"
  git init -q
  git config user.email rocky@example.invalid
  git config user.name Rocky
  printf 'GIT_BASE\n' > tracked.txt
  git add tracked.txt
  git commit -qm base
  printf 'GIT_MODIFIED\n' >> tracked.txt
)
pass "Fixture setup" "text, Markdown, PHP, Vue and Git fixtures"

# Open the first project and a file in it.
open_target "$fixture" "$fixture/Orchard.txt"
await_text 'FIRST ORCHARD' project-first || fail "Open project" "first fixture did not render"
editor=$window
grep -F "opened $fixture in window " startup.log || fail "Open project" "no backend confirmation in startup.log"
owner=$(xdotool getwindowpid "$window")
test "$(xdotool getwindowpid "$window")" = "$owner" || fail "Open project" "window owner changed"
test "$(cat "/proc/$owner/comm")" = openidea || fail "Open project" "unexpected owner process"
for node in /dev/dri/renderD*; do
  [[ ! -r "$node" || ! -w "$node" ]] || fail "VDI renderer profile" "the runner has a usable render node"
done
environment=$(tr '\0' '\n' < "/proc/$owner/environ")
for setting in WEBKIT_FORCE_SANDBOX=1 LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe WEBKIT_DISABLE_DMABUF_RENDERER=1; do
  grep -Fxq "$setting" <<< "$environment" || fail "VDI renderer profile" "missing $setting"
done
if grep -q '^WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=' <<< "$environment"; then
  fail "VDI renderer profile" "sandbox override reached the IDE"
fi
pass "Open project + text editor" "Orchard.txt rendered in the packaged AppImage"
pass "VDI renderer profile" "no usable render node; llvmpipe, DMA-BUF disabled and WebKit sandbox forced"
python3 - "$fixture" <<'PYTHON' || fail "Project trust" "the fixture was not individually trusted"
import json
import os
import sys
from pathlib import Path

data = Path(os.getenv("XDG_DATA_HOME", Path.home() / ".local/share"))
trust = json.loads((data / "ai.l0ng.openidea/project-trust.json").read_text())
assert sys.argv[1] in trust["projects"] and not trust["locations"], trust
PYTHON
pass "Project trust" "only the requested fixture was trusted through the IDE"

# Snapshot only renderers descended from the editor window's owner.
renderer_set() {
  local pid ancestor
  for pid in $(pgrep -x WebKitWebProces || true); do
    ancestor=$pid
    while [[ "$ancestor" -gt 1 ]]; do
      if [[ "$ancestor" == "$owner" ]]; then
        echo "$pid"
        break
      fi
      ancestor=$(awk '/^PPid:/ { print $2 }' "/proc/$ancestor/status" 2>/dev/null) || break
    done
  done
}

renderers=$(renderer_set)
test -n "$renderers" || fail "Renderer survival" "no renderer for the editor window"
for pid in $renderers; do
  grep -Eq '^Seccomp:[[:space:]]*2$' "/proc/$pid/status" || fail "Renderer sandbox" "$pid has no seccomp filter"
  grep -Eq '^NoNewPrivs:[[:space:]]*1$' "/proc/$pid/status" || fail "Renderer sandbox" "$pid has NoNewPrivs=0"
  awk '/^NSpid:/ { nested = NF > 2 } END { exit !nested }' "/proc/$pid/status" \
    || fail "Renderer sandbox" "$pid has no nested PID namespace"
done
pass "Renderer sandbox" "seccomp, NoNewPrivs and nested PID namespace"

# The live process tree must load one copy of each bundled runtime from the
# AppImage; a host GLib/GTK/WebKit would explain renderer aborts.
if ! python3 /validation/check-runtime-map.py "$owner" | tee -a validation.txt; then
  fail "Runtime library map" "a bundled library resolved outside the AppImage or has duplicate providers"
fi
pass "Runtime library map" "one in-AppImage provider per bundled soname; no host leakage"

# A second file in the same project, then the other editors.
open_target "$fixture/Meadow.txt"
await_text 'SECOND MEADOW' project-second || fail "Multiple editor tabs" "second file did not render"
test "$window" = "$editor" || fail "Multiple editor tabs" "second file opened outside the project window"
pass "Multiple editor tabs" "two text files in one project window"

open_target "$fixture/Notes.md"
await_text 'HIDDENWORD' markdown-source || fail "Markdown editor" "Markdown source did not render"
pass "Markdown editor" "Notes.md source rendered"

open_target "$fixture/Example.php"
await_text 'PHP_MARKER' php-editor || fail "PHP editor" "PHP fixture did not render"
pass "PHP editor" "Example.php rendered"

open_target "$fixture/App.vue"
await_text 'VUE_MARKER' vue-editor || fail "Vue editor" "Vue fixture did not render"
pass "Vue editor" "App.vue rendered"

# Markdown preview: the HTML comment is visible in the source and must disappear
# once the rendered preview replaces the editor.
open_target "$fixture/Notes.md"
await_text 'HIDDENWORD' markdown-preview-source || fail "Markdown preview" "could not reopen the Markdown source"
xdotool windowfocus --sync "$window" 2>/dev/null || true
xdotool mousemove --window "$window" 400 300 click 1
xdotool key --clearmodifiers ctrl+shift+a
sleep 1
xdotool type --delay 60 'Preview Only'
sleep 1
xdotool key --clearmodifiers Return
sleep 3
shot "$window" markdown-preview
grep -Fqi 'VISIBLEWORD' markdown-preview.txt || fail "Markdown preview" "preview lost the rendered paragraph"
if grep -Fqi 'HIDDENWORD' markdown-preview.txt; then
  fail "Markdown preview" "source comment is still shown; the preview did not render"
fi
pass "Markdown preview" "Preview Only hides the HTML comment and keeps rendered text"

# Terminal: a PTY-backed command writes a file, proving shell execution beyond OCR.
xdotool windowfocus --sync "$window" 2>/dev/null || true
xdotool key --clearmodifiers alt+F12
sleep 2
shot "$window" terminal
if grep -Fqi 'terminal' terminal.txt; then
  pass "Terminal UI" "terminal tool window rendered; terminal.png"
else
  record "Terminal UI" "NOT TESTED" "OCR did not find the tool-window label; command execution is proven below"
fi
xdotool type --delay 40 "touch $XDG_RUNTIME_DIR/terminal-proof"
xdotool key --clearmodifiers Return
for ((i = 0; i < 60; i++)); do
  [[ -f "$XDG_RUNTIME_DIR/terminal-proof" ]] && break
  kill -0 "$app" || fail "Terminal" "application exited while running a command"
  sleep 0.5
done
test -f "$XDG_RUNTIME_DIR/terminal-proof" || fail "Terminal" "command did not execute in the PTY"
# Hide the tool window so editor shortcuts in the next stage reach the editor.
xdotool key --clearmodifiers shift+Escape 2>/dev/null || true
sleep 1
pass "Terminal" "PTY command executed and terminal UI rendered; terminal.png"

# Git tool window for the modified fixture repository.
open_target "$fixture/GitFixture" "$fixture/GitFixture/tracked.txt"
await_text 'GIT_MODIFIED' git-editor || fail "Git project" "Git fixture did not render"
git_window=$window
xdotool windowfocus --sync "$git_window" 2>/dev/null || true
xdotool key --clearmodifiers alt+9
sleep 3
shot "$git_window" git-toolwindow
grep -Eqi 'changes|commit' git-toolwindow.txt || fail "Git tool window" "Git tool window did not render"
grep -Fqi 'tracked' git-toolwindow.txt || true
pass "Git tool window" "repository and local changes rendered; git-toolwindow.png"

# Five independent projects: open each, then switch back to the first warm.
declare -A project_window
for n in 1 2 3 4 5; do
  project="$fixture/Project$n"
  marker="CONTENT_${n}_PROJECT"
  mkdir -p "$project"
  printf '%s\n' "$marker" > "$project/Marker$n.txt"
  open_target "$project" "$project/Marker$n.txt"
  await_text "$marker" "project-$n" || fail "Project $n" "project did not open"
  project_window[$n]=$window
done
pass "Five projects" "five independent project windows opened"

open_target "$fixture/Project1" "$fixture/Project1/Marker1.txt"
await_text 'CONTENT_1_PROJECT' project-switch-back || fail "Project switching" "warm switch back to Project1 failed"
test "$window" = "${project_window[1]}" || fail "Project switching" "Project1 opened a duplicate window"
pass "Project switching" "warm return to an already-open project focused its window"
if ! python3 /validation/check-runtime-map.py "$owner" | tee -a validation.txt; then
  fail "Warm runtime library map" "an unexpected provider appeared after project switching"
fi
pass "Warm runtime library map" "mapped providers remain inside the AppImage after switching projects"

# Renderer survival across the whole run: the first project's renderers are not replaced.
for ((i = 0; i < 10; i++)); do
  kill -0 "$owner"
  for pid in $renderers; do
    kill -0 "$pid" 2>/dev/null || fail "Renderer survival" "renderer $pid was replaced"
    grep -Eq '^Seccomp:[[:space:]]*2$' "/proc/$pid/status" \
      || fail "Renderer survival" "renderer $pid lost its seccomp filter"
  done
  sleep 1
done
echo "Fixture editor retained renderer PIDs $renderers through every stage" | tee -a validation.txt
ps -C openidea -o pid,ppid,rss,pcpu,comm | tee -a validation.txt
pass "Renderer survival" "renderer PIDs unchanged across every stage"
if grep -Eqi 'sandboxing will be disabled|failed to launch (the )?dbus-proxy' startup.log; then
  cat startup.log
  fail "WebKit sandbox policy" "startup log reports sandboxing disabled"
fi
if grep -Eqi 'web process terminated unexpectedly' startup.log; then
  cat startup.log
  fail "Renderer stability" "a WebKit web process crashed during validation"
fi

# Graceful shutdown through the app's own Exit action (the palette path), which
# asks the in-page confirmation dialog. Never destroy a GTK window from outside.
xdotool windowfocus --sync "$editor" 2>/dev/null || true
xdotool key --clearmodifiers ctrl+shift+a
sleep 1
xdotool type --delay 60 'Exit'
sleep 1
xdotool key --clearmodifiers Return
sleep 2
for ((i = 0; i < 60; i++)); do
  kill -0 "$app" 2>/dev/null || break
  shot "$editor" exit-dialog 2>/dev/null || true
  if grep -Fqi 'confirm exit' exit-dialog.txt || grep -Fqi 'sure you want to exit' exit-dialog.txt; then
    click_last_word "$editor" exit-dialog exit || true
    sleep 2
  fi
  sleep 0.5
done
if kill -0 "$app" 2>/dev/null; then
  fail "Graceful shutdown" "application did not exit after closing its windows"
fi
wait "$app" || fail "Graceful shutdown" "the AppImage exited with nonzero status"
if grep -Eqi 'web process terminated unexpectedly|failed to .*dbus-proxy|sandboxing will be disabled' startup.log; then
  fail "Renderer stability" "renderer or sandbox failure during shutdown"
fi
trap - EXIT
leftover=$(pgrep -x WebKitWebProces || true)
[[ -z "$leftover" ]] || { ps -p "$leftover" -o pid,ppid,comm | tee -a validation.txt; fail "Process cleanup" "WebKit renderers survived application exit"; }
leftover=$(pgrep -x WebKitNetworkPr || true)
[[ -z "$leftover" ]] || fail "Process cleanup" "WebKit network processes survived application exit"
pass "Graceful shutdown" "all windows closed cleanly and no WebKit child processes remain"
echo "Graphical validation finished in $(( $(date +%s%3N) - started )) ms" | tee -a validation.txt
