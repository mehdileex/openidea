#!/usr/bin/env bash
# Catalog the exact AppDir and the source lockfiles used by the compiled IDE.
set -euo pipefail
appdir=$1
output=$2
asset=$3
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

release=syft_1.57.2_linux_amd64.tar.gz
curl --fail --location --retry 3 \
  -o "$work/$release" "https://github.com/anchore/syft/releases/download/v1.57.2/$release"
echo "ad92bd3ec1b94a3df01d4d0aec199afa9c42b72e86da436ff5f837914d32706b  $work/$release" |
  sha256sum --check
tar -xf "$work/$release" -C "$work" syft
install -d "$work/source"
cp Cargo.lock package.json pnpm-lock.yaml "$work/source/"
export SYFT_CHECK_FOR_APP_UPDATE=false
"$work/syft" scan "dir:$work/source" --source-name OpenIDEA-source \
  -o "spdx-json=$output/$asset.source.spdx.json"
"$work/syft" scan "dir:$appdir" --source-name OpenIDEA-AppDir \
  -o "spdx-json=$output/$asset.payload.spdx.json"

# A payload cataloger cannot identify every loose ELF or statically linked
# component. Keep file hashes for all original payload files as well.
(cd "$appdir" && find . -type f -print0 | sort -z | xargs -0 sha256sum) \
  > "$output/$asset.payload.sha256"
python3 - "$output/$asset.source.spdx.json" "$output/$asset.payload.spdx.json" <<'PYTHON'
import json
import sys
from pathlib import Path

source, payload = (json.loads(Path(path).read_text()) for path in sys.argv[1:])
assert source["spdxVersion"] and payload["spdxVersion"]
locators = {
    ref["referenceLocator"]
    for package in source["packages"]
    for ref in package.get("externalRefs", [])
}
for ecosystem in ("cargo", "npm"):
    assert any(locator.startswith(f"pkg:{ecosystem}/") for locator in locators), ecosystem
PYTHON
