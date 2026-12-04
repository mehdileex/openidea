#!/usr/bin/env python3
"""
patch-webkit.py
~~~~~~~~~~~~~~~

Patches NUL-terminated /opt/conda absolute paths in conda-compiled
WebKit shared libraries to relative ././... paths so the AppImage can run
without a /opt/conda prefix.  This is idempotent and preserves ELF
byte-length by NUL-padding the replacement strings.

Target libraries (as extracted from conda):
  - lib/libwebkit2gtk-4.1.so.0.17.10
  - lib/libjavascriptcoregtk-4.1.so.0.8.8

Mappings (full NUL-terminated string -> NUL-padded relative path):
  /opt/conda/libexec/webkit2gtk-4.1          -> ././libexec/webkit2gtk-4.1
  /opt/conda/lib/webkit2gtk-4.1/injected-bundle/ -> ././lib/webkit2gtk-4.1/injected-bundle/
  /opt/conda/bin/bwrap                       -> ././bin/bwrap
  /opt/conda/bin/xdg-dbus-proxy              -> ././bin/xdg-dbus-proxy
  /opt/conda/share/locale                    -> ././share/locale
  /opt/conda/share                           -> ././share
  /opt/conda/lib                             -> ././lib
"""

import os
import re
import sys
import struct

# ---------------------------------------------------------------------------
# Mapping: full NUL-terminated source string -> relative replacement.
# Each source must be an exact NUL-terminated substring of the target .so/.so.N file.
# Replacements are shorter, so we NUL-pad to the original source length.
# ---------------------------------------------------------------------------
PATH_MAPS = [
    # (source_bytes_with_trailing_NUL, replacement_bytes_without_trailing_NUL)
    (b"/opt/conda/libexec/webkit2gtk-4.1\x00", b"././libexec/webkit2gtk-4.1"),
    (b"/opt/conda/lib/webkit2gtk-4.1/injected-bundle/\x00", b"././lib/webkit2gtk-4.1/injected-bundle/"),
    (b"/opt/conda/bin/bwrap\x00", b"././bin/bwrap"),
    (b"/opt/conda/bin/xdg-dbus-proxy\x00", b"././bin/xdg-dbus-proxy"),
    (b"/opt/conda/share/locale\x00", b"././share/locale"),
    (b"/opt/conda/share\x00", b"././share"),
    (b"/opt/conda/lib\x00", b"././lib"),
]

# ---------------------------------------------------------------------------
# Helper: find all NUL-terminated occurrences of a pattern in data.
# Returns list of (start_offset, end_offset) in bytes.  Offsets are start
# inclusive, end exclusive (pointing at the NUL byte).
# ---------------------------------------------------------------------------
def find_nul_occurrences(data: bytes, pattern: bytes) -> list:
    """Find every occurrence of `pattern` followed by a NUL byte in `data`."""
    occurrences = []
    search_from = 0
    while True:
        idx = data.find(pattern, search_from)
        if idx == -1:
            break
        # Check that a NUL byte follows immediately
        if idx + len(pattern) < len(data) and data[idx + len(pattern)] == 0:
            occurrences.append((idx, idx + len(pattern) + 1))  # include the NUL
            search_from = idx + 1
        else:
            search_from = idx + 1
    return occurrences

# ---------------------------------------------------------------------------
# Helper: patch a single .so/.so.N file, replacing all NUL-terminated
# /opt/conda paths with ././... relative paths.  Returns True if any change
# was made.
# ---------------------------------------------------------------------------
def patch_library_file(filepath: str) -> bool:
    """Patch one ELF shared library, replacing /opt/conda paths with ././ paths."""
    if not os.path.isfile(filepath):
        print(f"  [skip] not found: {filepath}")
        return False

    with open(filepath, "rb") as f:
        data = bytearray(f.read())

    any_changed = False

    for src_pat, repl_pat in PATH_MAPS:
        # Find all NUL-terminated occurrences of the source pattern
        occurrences = find_nul_occurrences(data, src_pat)
        if not occurrences:
            continue

        src_len = len(src_pat)          # includes trailing NUL
        repl_len = len(repl_pat)        # does NOT include trailing NUL

        for off_start, off_end in occurrences:
            # We must replace exactly src_len bytes (src_pat + NUL)
            # with repl_pat + enough NULs to fill the gap.
            repl_with_pad = repl_pat + b"\x00" * (src_len - repl_len)

            # Sanity: the replacement must not be longer than the original
            if len(repl_with_pad) != src_len:
                print(f"  [error] replacement length mismatch in {filepath} "
                      f"src_len={src_len} repl_len={repl_len}")
                continue

            # Perform the byte replacement
            data[off_start:off_end] = repl_with_pad
            any_changed = True
            print(f"  [patch] {filepath}:{off_start} -> '{repl_pat}' "
                  f"(padded with {src_len - repl_len} NUL bytes)")

    if not any_changed:
        return False

    # Write back only if changed; preserve original mode
    with open(filepath, "wb") as f:
        f.write(data)

    return True


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
def main():
    # Resolve library paths relative to the script workspace, but also allow
    # absolute paths passed as arguments.
    lib_dirs = []

    # If arguments given, use them directly
    if len(sys.argv) > 1:
        lib_dirs = sys.argv[1:]
    else:
        # Default: look under the scripts/rocky relative to the repo root
        # The conda lib/ is at /opt/conda/lib; we'll be given paths via CI
        lib_dirs = ["/opt/conda/lib", "/opt/conda/libexec/webkit2gtk-4.1",
                     "/opt/conda/lib/webkit2gtk-4.1/injected-bundle"]

    all_changed = False
    for base in lib_dirs:
        # Walk and find .so and .so.N files
        for root, _dirs, files in os.walk(base):
            for fname in files:
                fpath = os.path.join(root, fname)
                # Only patch ELF shared objects
                try:
                    with open(fpath, "rb") as _f:
                        header = _f.read(4)
                    if header[:4] != b"\x7fELF":
                        continue
                except Exception:
                    continue

                changed = patch_library_file(fpath)
                if changed:
                    all_changed = True

    if all_changed:
        print("\nPatch complete. Re-run is idempotent – no further changes will be made.")
    else:
        print("\nNo /opt/conda paths found to patch (already patched or not present).")


if __name__ == "__main__":
    main()
