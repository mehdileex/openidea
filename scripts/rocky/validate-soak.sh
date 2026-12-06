#!/usr/bin/env bash
# Sustained graphical soak for the packaged AppImage: a >100k-file project,
# five-project switching, editor keystrokes, high-volume terminal output, crash
# checks and resource samples. Run through validate.sh with
# OPENIDEA_UI_SCRIPT=/validation/validate-soak.sh.
set -euo pipefail

cd "$OPENIDEA_VALIDATION_DIR"
matrix="$OPENIDEA_VALIDATION_DIR/matrix.txt"
perf="$OPENIDEA_VALIDATION_DIR/perf.txt"
: > "$matrix"
: > "$perf"
started=$(date +%s%3N)
minutes=${OPENIDEA_SOAK_MINUTES:-30}
export RUST_LOG="${RUST_LOG:-info}"
unset WEBKIT_DISABLE_DMABUF_RENDERER

record() { printf '%s|%s|%s\n' "$1" "$2" "$3" | tee -a "$matrix" >> validation.txt; }
pass() { record "$1" PASS "$2"; }
fail() { record "$1" FAIL "$2"; echo "FAILED: $1 ($2)" >&2; exit 1; }

shot() { import -window "$1" "$2.png" 2>/dev/null && tesseract "$2.png" stdout 2>/dev/null > "$2.txt"; }
ocr_tsv() { shot "$1" "$2" && tesseract "$2.png" stdout tsv 2>/dev/null > "$2.tsv"; }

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

await_text() {
  local marker=$1 capture=$2 id
  for ((i = 0; i < 180; i++)); do
    kill -0 "$app"
    while read -r id; do
      [[ -n "$id" ]] || continue
      shot "$id" "$capture" || continue
      if grep -Fqi 'Trust and Open' "$capture.txt"; then
        click_phrase "$id" "${capture}-dialog" trust folder \
          || click_phrase "$id" "${capture}-dialog" trust project \
          || click_last_word "$id" "${capture}-dialog" preview \
          || true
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

open_target() { timeout 30 "$OPENIDEA_VALIDATION_ASSET" --cli "$@" >> startup.log 2>&1; }

sample() { python3 /validation/measure.py "$owner" "${1:-10}" | tee -a "$perf"; }
cpu_of() { sed -n 's/.*cpu_percent_of_one_core=\([0-9.]*\).*/\1/p' <<<"$1"; }

base="$XDG_RUNTIME_DIR"
large="$base/LargeRepo"
python3 - "$large" <<'PY'
import os
import sys

root = sys.argv[1]
for shard in range(100):
    directory = os.path.join(root, "src", f"shard{shard:03d}")
    os.makedirs(directory, exist_ok=True)
    for index in range(1000):
        with open(os.path.join(directory, f"file{index:04d}.txt"), "w") as file:
            file.write(f"MARKER {shard} {index}\n")
PY
fixture=$(readlink -f "$base")
files=$(find "$large" -type f | wc -l)
[[ "$files" -ge 100000 ]] || fail "Large repository" "only $files files generated"
for n in 1 2 3 4 5; do
  mkdir -p "$base/Project$n"
  printf 'SOAK_CONTENT_%s\n' "$n" > "$base/Project$n/Marker.txt"
done
pass "Large repository" "$files files generated under $large"

"$OPENIDEA_VALIDATION_ASSET" > startup.log 2>&1 &
app=$!
trap 'kill "$app" 2>/dev/null || true' EXIT

window=
for ((i = 0; i < 90; i++)); do
  kill -0 "$app"
  window=$(xdotool search --onlyvisible --name '^OpenIDEA' | tail -1 || true)
  if [[ -n "$window" ]]; then
    shot "$window" soak-welcome
    if grep -qi 'new project' soak-welcome.txt; then
      break
    fi
  fi
  sleep 1
done
grep -qi 'new project' soak-welcome.txt || fail "Soak start" "welcome screen did not render"
owner=$(xdotool getwindowpid "$window")
pass "Soak start" "welcome screen rendered"

opened=$(date +%s%3N)
open_target "$large" "$large/src/shard000/file0000.txt"
await_text 'MARKER 0 0' soak-large || fail "Large project open" "the editor did not render the marker file"
editor=$window
open_ms=$(( $(date +%s%3N) - opened ))
echo "Large project opened and rendered in $open_ms ms" | tee -a "$perf"
pass "Large project open" "$files files; marker rendered in $open_ms ms"

if ! python3 /validation/check-runtime-map.py "$owner" | tee -a "$perf"; then
  fail "Runtime library map" "a bundled library resolved outside the AppImage or has duplicate providers"
fi
pass "Runtime library map" "one in-AppImage provider per bundled soname; no host leakage"

# Wait for indexing to settle: idle CPU must fall below 20% of one core.
settled=0
for ((attempt = 1; attempt <= 40; attempt++)); do
  sleep 15
  kill -0 "$app" || fail "Indexing" "application exited while indexing"
  result=$(sample 10)
  cpu=$(cpu_of "$result")
  echo "indexing settle ${attempt}: $result" | tee -a "$perf"
  if awk -v cpu="$cpu" 'BEGIN { exit !(cpu < 20) }'; then
    settled=1
    break
  fi
done
[[ "$settled" == 1 ]] || fail "Indexing" "CPU did not settle below 20% of one core within 10 minutes"
pass "Indexing settles" "idle CPU below 20% of one core after indexing; see perf.txt"
settle_sample=$(sample 10)

# Keep the source file open and cycle through five projects every five minutes.
last_slot=-1
soak_start=$(date +%s)
while [[ $(( $(date +%s) - soak_start )) -lt $(( minutes * 60 )) ]]; do
  kill -0 "$app" || fail "Soak" "application exited during the soak"
  pgrep -x WebKitWebProces >/dev/null || fail "Soak" "no WebKit renderer is alive"
  if grep -q 'web process terminated unexpectedly' startup.log; then
    fail "Soak" "a WebKit web process crashed during the soak"
  fi
  if grep -Eqi 'sandboxing will be disabled|failed to launch (the )?dbus-proxy' startup.log; then
    fail "Soak" "the WebKit sandbox was disabled"
  fi

  # Normal editing activity in the focused editor.
  xdotool windowfocus --sync "$window" 2>/dev/null || true
  xdotool mousemove --window "$window" 500 350 click 1 2>/dev/null || true
  xdotool type --delay 20 'x' 2>/dev/null || true
  xdotool key --clearmodifiers BackSpace 2>/dev/null || true

  elapsed=$(( $(date +%s) - soak_start ))
  slot=$(( elapsed / 300 ))
  if [[ "$slot" != "$last_slot" ]]; then
    last_slot=$slot
    for n in 1 2 3 4 5; do
      open_target "$base/Project$n" "$base/Project$n/Marker.txt"
      await_text "SOAK_CONTENT_$n" "soak-project-$n" || fail "Soak project switch" "Project$n did not render"
    done
    open_target "$large" "$large/src/shard000/file0000.txt"
    await_text 'MARKER 0 0' soak-large-return || fail "Soak project switch" "LargeRepo did not render on return"
    # High-volume terminal output must not kill the renderer.
    xdotool windowfocus --sync "$window" 2>/dev/null || true
    xdotool key --clearmodifiers alt+F12
    sleep 1
    xdotool type --delay 5 'for i in $(seq 1 3000); do echo soak$i; done'
    xdotool key --clearmodifiers Return
    sleep 3
    kill -0 "$app" || fail "Soak terminal" "application exited during terminal output"
    pgrep -x WebKitWebProces >/dev/null || fail "Soak terminal" "renderer died during terminal output"
    # Hide the tool window so the next cycle's editing input reaches the editor and
    # the following Alt+F12 reopens (rather than toggles) the terminal.
    xdotool key --clearmodifiers shift+Escape 2>/dev/null || true
    result=$(sample 5)
    echo "soak minute $(( elapsed / 60 )): $result" | tee -a "$perf"
  fi
  sleep 30
done

final=$(sample 10)
echo "final: $final" | tee -a "$perf"
rss=$(sed -n 's/.*rss_kib=\([0-9]*\).*/\1/p' <<<"$final")
echo "Final application-tree RSS: $(( rss / 1024 )) MiB" | tee -a validation.txt
pass "30-minute soak" "$(( minutes )) minutes of edits, switches and terminal output; see perf.txt"

# Graceful shutdown through the app's own Exit action, as in the short run.
xdotool windowfocus --sync "$editor" 2>/dev/null || true
xdotool key --clearmodifiers ctrl+shift+a
sleep 1
xdotool type --delay 60 'Exit'
sleep 1
xdotool key --clearmodifiers Return
sleep 2
for ((i = 0; i < 60; i++)); do
  kill -0 "$app" 2>/dev/null || break
  shot "$editor" soak-exit 2>/dev/null || true
  if grep -Fqi 'confirm exit' soak-exit.txt || grep -Fqi 'sure you want to exit' soak-exit.txt; then
    click_last_word "$editor" soak-exit exit || true
    sleep 2
  fi
  sleep 0.5
done
if kill -0 "$app" 2>/dev/null; then
  windows=$(xdotool search --onlyvisible --pid "$owner" 2>/dev/null || true)
  for id in $windows; do
    xdotool windowclose "$id" 2>/dev/null || true
    sleep 0.3
  done
  for ((i = 0; i < 40; i++)); do
    kill -0 "$app" 2>/dev/null || break
    sleep 0.5
  done
fi
kill -0 "$app" 2>/dev/null && fail "Soak shutdown" "application did not exit"
wait "$app" 2>/dev/null || true
trap - EXIT
leftover=$(pgrep -x WebKitWebProces || true)
[[ -z "$leftover" ]] || fail "Soak cleanup" "WebKit renderers survived application exit"
pass "Soak shutdown" "clean exit and no orphaned WebKit processes"
echo "Soak finished in $(( $(date +%s%3N) - started )) ms" | tee -a validation.txt
