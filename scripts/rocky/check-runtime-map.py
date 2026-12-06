"""Audit mapped ELF providers in the live AppImage process tree."""
import os
from pathlib import Path
import re
import subprocess
import sys
from collections import defaultdict

# These libraries must be present in the IDE and its WebKit process tree.
REQUIRED = {
    "libglib-2.0.so.0",
    "libgobject-2.0.so.0",
    "libgio-2.0.so.0",
    "libgtk-3.so.0",
    "libgdk-3.so.0",
    "libsoup-3.0.so.0",
    "libwebkit2gtk-4.1.so.0",
    "libjavascriptcoregtk-4.1.so.0",
    "libstdc++.so.6",
}
CORE_PROCESSES = {"openidea", "WebKitWebProces", "WebKitNetworkPr"}
APPIMAGE_ROOT = re.compile(r"^/tmp/(?:\.mount_[^/]+|appimage_extracted_[^/]+)(?:/|$)")
LIBRARY_NAME = re.compile(r"\.so(?:\.|$)")
SONAME = re.compile(r"\(SONAME\).*?\[([^]]+)\]")


def process_tree(root):
    processes = {}
    for entry in Path("/proc").iterdir():
        if not entry.name.isdecimal():
            continue
        try:
            name, fields = (entry / "stat").read_text().rsplit(")", 1)
            state, parent, *_ = fields.split()
            if state != "Z":
                processes[int(entry.name)] = (int(parent), name.split("(", 1)[1])
        except (OSError, ValueError):
            continue

    for pid in sorted(processes):
        ancestor = pid
        while ancestor > 1:
            if ancestor == root:
                yield pid, processes[pid][1]
                break
            ancestor = processes.get(ancestor, (1, ""))[0]


def mapped_files(pid):
    with open(f"/proc/{pid}/maps") as file:
        for line in file:
            fields = line.rstrip("\n").split(None, 5)
            if len(fields) == 6 and fields[5].startswith("/"):
                yield fields[5].removesuffix(" (deleted)")


def library_soname(path):
    # Filesystem names may include the full version, while DT_NEEDED identifies
    # the ABI by its SONAME. Some dynamically loaded plugins have no SONAME.
    dynamic = subprocess.run(
        ["readelf", "-dW", path], capture_output=True, text=True, check=True
    ).stdout
    match = SONAME.search(dynamic)
    return match[1] if match else path.name


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: check-runtime-map.py <app-pid>")
    root = int(sys.argv[1])
    app = Path(os.readlink(f"/proc/{root}/exe")).resolve()
    bundle = next((parent for parent in app.parents if (parent / "AppRun").is_file()), None)
    if not bundle:
        raise SystemExit(f"cannot find the AppImage root of pid {root}")

    library_dir = bundle / "usr/lib"
    inventory = {path.name for path in library_dir.rglob("*") if LIBRARY_NAME.search(path.name)}
    environment = Path(f"/proc/{root}/environ").read_bytes().split(b"\0")
    failures = []
    if b"LD_LIBRARY_PATH=" + os.fsencode(library_dir) not in environment:
        failures.append("the IDE's LD_LIBRARY_PATH differs from the bundled usr/lib")

    providers = defaultdict(set)
    host = defaultdict(set)
    audited = set()
    sonames = {}
    for pid, name in process_tree(root):
        if name not in CORE_PROCESSES and not name.startswith("WebKit"):
            continue
        audited.add(name)
        try:
            paths = sorted(set(mapped_files(pid)))
        except OSError as error:
            failures.append(f"could not read {name} ({pid}) maps: {error}")
            continue
        print(f"runtime-map: pid={pid} process={name} mappings={len(paths)}")
        if not paths:
            failures.append(f"no file mappings for {name} ({pid})")
        for value in paths:
            path = Path(value)
            in_bundle = path.is_relative_to(bundle)
            if path.is_relative_to("/opt/openidea-webkit") or (not in_bundle and APPIMAGE_ROOT.match(value)):
                failures.append(f"{name} ({pid}) mapped a foreign runtime file: {value}")
            if not LIBRARY_NAME.search(path.name):
                continue
            try:
                if path not in sonames:
                    sonames[path] = library_soname(path)
                soname = sonames[path]
            except (OSError, subprocess.CalledProcessError) as error:
                failures.append(f"could not read ELF SONAME for {value}: {error}")
                continue
            (providers if in_bundle else host)[soname].add(value)

    for name in sorted(CORE_PROCESSES - audited):
        failures.append(f"missing process: {name}")
    for soname in sorted(REQUIRED - providers.keys()):
        failures.append(f"missing bundled provider: {soname}")
    for soname, paths in sorted(providers.items()):
        print(f"  bundle {soname}: {', '.join(sorted(paths))}")
        if len(paths) != 1:
            failures.append(f"{soname} has multiple bundled providers")
    for soname, paths in sorted(host.items()):
        print(f"  host {soname}: {', '.join(sorted(paths))}")
        if soname in inventory or soname in providers:
            failures.append(f"{soname} mapped outside the bundle")

    for failure in sorted(set(failures)):
        print(f"runtime-map: FAIL {failure}")
    if failures:
        raise SystemExit(1)
    print(f"runtime-map: PASS ({len(providers)} bundled providers, {len(host)} host providers)")


if __name__ == "__main__":
    main()
