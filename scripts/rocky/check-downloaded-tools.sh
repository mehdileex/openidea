#!/usr/bin/env bash
# Exercise representative IDE-managed tools using the host's loader and libc.
set -euo pipefail
unset LD_LIBRARY_PATH LD_PRELOAD

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export XDG_CACHE_HOME="$work/cache" XDG_CONFIG_HOME="$work/config" CODEX_HOME="$work/codex"
mkdir -p "$CODEX_HOME"

download() {
  local name=$1 url=$2 hash=$3
  curl --fail --location --retry 3 -o "$name" "$url"
  printf '%s  %s\n' "$hash" "$name" | sha256sum --check
}

download ruff.whl \
  https://files.pythonhosted.org/packages/f0/20/fecedea2209f574ab92033b344e01a7f0c2dc76c6d6d19a14c9f8141173f/ruff-0.17.3-py3-none-manylinux_2_17_x86_64.manylinux2014_x86_64.whl \
  7fa4b0f931cdbcb8a52044f370a3eb429fb42eb88807b0e800fcaa98dd42b24e
python3 -m zipfile -e ruff.whl ruff
ruff=$(find ruff -path '*/scripts/ruff' -type f)
test -f "$ruff"
chmod 755 "$ruff"
"$ruff" --version
timeout 10 python3 - "$ruff" <<'PYTHON'
import json
import subprocess
import sys

def frame(message):
    data = json.dumps(message).encode()
    return b"Content-Length: %d\r\n\r\n" % len(data) + data

with subprocess.Popen([sys.argv[1], "server"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
    def send(message):
        proc.stdin.write(frame(dict(jsonrpc="2.0", **message)))
        proc.stdin.flush()

    def response(request_id):
        while True:
            headers = {}
            while True:
                line = proc.stdout.readline()
                if line == b"\r\n":
                    break
                if not line:
                    raise SystemExit("Ruff closed the language-server stream")
                name, value = line.split(b":", 1)
                headers[name.lower()] = value.strip()
            result = json.loads(proc.stdout.read(int(headers[b"content-length"])))
            if result.get("id") == request_id:
                return result

    send({"id": 1, "method": "initialize", "params": {"capabilities": {}, "rootUri": None}})
    result = response(1)
    if not result.get("result", {}).get("capabilities"):
        raise SystemExit(f"Ruff failed to initialize: {result}")
    send({"method": "initialized", "params": {}})
    send({"id": 2, "method": "shutdown"})
    if "error" in response(2):
        raise SystemExit("Ruff failed to shut down")
    send({"method": "exit"})
    if proc.wait(timeout=3):
        raise SystemExit("Ruff returned a nonzero exit status")
print("Ruff initialized and shut down over LSP on Rocky Linux.")
PYTHON

download codex.tar.gz \
  https://github.com/openai/codex/releases/download/rust-v0.100.0/codex-x86_64-unknown-linux-musl.tar.gz \
  84a9ee70b779b658cc7dd3a45daed3f56eba30b3860156b716c81c3c33496946
tar -xzf codex.tar.gz codex-x86_64-unknown-linux-musl
timeout 10 ./codex-x86_64-unknown-linux-musl --version
timeout 10 ./codex-x86_64-unknown-linux-musl app-server --help >/dev/null
echo "The downloaded Codex app-server command is available on Rocky Linux."
