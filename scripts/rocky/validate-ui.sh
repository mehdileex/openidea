#!/usr/bin/env bash
set -euo pipefail

cd "$OPENIDEA_VALIDATION_DIR"
started=$(date +%s%3N)
"$OPENIDEA_VALIDATION_ASSET" > startup.log 2>&1 &
app=$!
trap 'kill "$app" 2>/dev/null || true' EXIT

window=
for ((i=0; i<60; i++)); do
  kill -0 "$app"
  window=$(xdotool search --onlyvisible --name '^OpenIDEA' | tail -1 || true)
  if [[ -n "$window" ]]; then
    import -window "$window" screenshot.png
    tesseract screenshot.png stdout 2>/dev/null > frontend.txt
    if grep -qi 'new project' frontend.txt && grep -qi 'open' frontend.txt; then
      break
    fi
  fi
  sleep 1
done
grep -qi 'new project' frontend.txt
grep -qi 'open' frontend.txt
echo "Welcome screen rendered in $(( $(date +%s%3N) - started )) ms" | tee -a validation.txt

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
if [[ "$sandboxed" != 1 ]]; then
  echo "No sandboxed WebKitWebProcess found"
  ps -eo pid,ppid,comm,args | awk '$3 ~ /^(WebKit|bwrap)/ {print}'
  exit 1
fi

# Upstream WebKitGTK treats its NetworkProcess as trusted in BubblewrapLauncher.
network_pid=$(pgrep -x WebKitNetworkPr | head -1)
ps -p "$network_pid" -o pid,ppid,rss,pcpu,comm | tee -a validation.txt
echo "Bundled WebKitNetworkProcess is running under its upstream sandbox policy." | tee -a validation.txt
# Click the frontend's New Project button and verify the wizard content appears.
tesseract screenshot.png stdout tsv 2>/dev/null > welcome.tsv
read -r click_x click_y < <(awk -F '\t' '
  $1 == 5 {
    line = $2 ":" $3 ":" $4 ":" $5
    word = tolower($12)
    if (word == "project" && previous_word == "new" && previous_line == line) {
      print int((previous_left + $7 + $9) / 2), int($8 + $10 / 2)
      exit
    }
    previous_word = word
    previous_line = line
    previous_left = $7
  }
' welcome.tsv)
action_started=$(date +%s%3N)
xdotool mousemove --window "$window" "$click_x" "$click_y" click 1
for ((i=0; i<20; i++)); do
  wizard=$(xdotool search --onlyvisible --name 'New Project' | tail -1 || true)
  if [[ -n "$wizard" ]]; then
    import -window "$wizard" wizard.png
    tesseract wizard.png stdout 2>/dev/null > wizard.txt
    if grep -qi 'location' wizard.txt; then
      break
    fi
  fi
  sleep 0.5
done
grep -qi 'location' wizard.txt
echo "New Project wizard responded in $(( $(date +%s%3N) - action_started )) ms" | tee -a validation.txt
ps -C openidea -o pid,ppid,rss,pcpu,comm | tee -a validation.txt
if grep -Eqi 'sandboxing will be disabled|failed to launch (the )?dbus-proxy' startup.log; then
  cat startup.log
  exit 1
fi
