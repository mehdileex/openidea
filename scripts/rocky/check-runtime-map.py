"""Audit the runtime library map of a running OpenIDEA process tree.

A coherent AppImage must load every library it bundles from the extracted
AppImage, not from the host. This reads `/proc/<pid>/maps` for the application
and all of its descendants (including the sandboxed WebKit processes), groups
mappings by soname, and fails on:

* a bundled soname also mapped from the host (two GLibs, two GTKs, ...);
* two different files for a soname that must have exactly one provider;
* any mapping from the build-time prefix (`/opt/openidea-webkit`);
* any process mapping files from a different AppImage extraction;
* a non-kernel host library that is not an explicitly expected host module
  (glibc, NSS, AT-SPI, input methods, driver blobs) is reported, and any such
  host library whose soname is also bundled is a hard failure.

Usage: check-runtime-map.py <app-pid>

Prints one machine-readable summary line plus detail lines. Exit status is
non-zero on an incoherent map.
"""
import os
import re
import sys
from collections import defaultdict

# Kernels that intentionally stay on the host glibc installation.
HOST_KERNEL = re.compile(
    r"^(?:ld-linux[^/]*\.so\.\d+|lib(?:c|m|mvec|dl|pthread|rt|anl|resolv|util|thread_db|nss_[^/]+|nsl)\.so\.\d+)$"
)
# Host modules a GTK application legitimately loads from its session: the
# accessibility bridge, input methods and vendor/VDI driver blobs. Everything
# else must come from the AppImage.
HOST_MODULE = re.compile(
    r"(?:^|/)(?:libatk-bridge|libatspi|libgail|libdbind|libnvidia|libcuda|libGLX_nvidia|libEGL_nvidia|"
    r"libvdpau|libctx|im-[^/]+|gconv/[^/]+|libnss_[^/]+)\.so"
)
# Sonames that must have exactly one provider in the whole process tree.
SINGLETON = (
    "libglib-2.0.so.0",
    "libgobject-2.0.so.0",
    "libgio-2.0.so.0",
    "libgmodule-2.0.so.0",
    "libgthread-2.0.so.0",
    "libgtk-3.so.0",
    "libgdk-3.so.0",
    "libsoup-3.0.so.0",
    "libwebkit2gtk-4.1.so.0",
    "libjavascriptcoregtk-4.1.so.0",
    "libcairo.so.2",
    "libpango-1.0.so.0",
    "libharfbuzz.so.0",
    "libstdc++.so.6",
    "libgcc_s.so.1",
)
# A name that appears bundled must never be supplied by the host.
BUNDLED = set(SINGLETON) | {
    "libepoxy.so.0",
    "libgallium-26.1.1.so",
    "libLLVM.so.22.1",
    "libEGL.so.1",
    "libGL.so.1",
    "libGLX.so.0",
}


def process_tree(root: int) -> dict[int, int]:
    parents = {}
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        try:
            with open(f"/proc/{name}/stat", "rb") as file:
                fields = file.read().rsplit(b")", 1)[1].split()
            parents[int(name)] = int(fields[1])
        except (OSError, IndexError, ValueError):
            continue
    found = {}
    for pid, _ in parents.items():
        current = pid
        while current > 1:
            if current == root:
                found[pid] = parents.get(pid, 1)
                break
            current = parents.get(current, 1)
    return found


def bundle_root(pid: int) -> str | None:
    try:
        exe = os.path.realpath(f"/proc/{pid}/exe")
    except OSError:
        return None
    path = os.path.dirname(exe)
    while path != "/":
        if os.path.exists(os.path.join(path, "AppRun")):
            return path
        path = os.path.dirname(path)
    return None


def comm(pid: int) -> str:
    try:
        with open(f"/proc/{pid}/comm") as file:
            return file.read().strip()
    except OSError:
        return "?"


def maps(pid: int):
    try:
        with open(f"/proc/{pid}/maps") as file:
            for line in file:
                parts = line.rstrip("\n").split(None, 5)
                if len(parts) < 6:
                    continue
                path = parts[5]
                if path.startswith("/") and " (deleted)" in path:
                    path = path.replace(" (deleted)", "")
                if path.startswith("/"):
                    yield path
    except OSError:
        return


def environment(pid: int) -> dict[str, str]:
    try:
        with open(f"/proc/{pid}/environ", "rb") as file:
            raw = file.read()
    except OSError:
        return {}
    result = {}
    for entry in raw.split(b"\0"):
        key, _, value = entry.partition(b"=")
        if key:
            result[key.decode(errors="replace")] = value.decode(errors="replace")
    return result


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit("usage: check-runtime-map.py <app-pid>")
    root = int(sys.argv[1])
    tree = process_tree(root)
    if not tree:
        raise SystemExit("no processes found for the application")

    roots = {pid: bundle_root(pid) for pid in tree}
    expected = roots.get(root)
    if not expected:
        raise SystemExit(f"cannot find the AppImage root of pid {root}")
    expected = os.path.realpath(expected)

    providers: dict[str, set[str]] = defaultdict(set)
    unexpected_host: list[str] = []
    foreign_roots: list[str] = []
    prefix_leaks: list[str] = []
    bundled_files = 0
    host_files = 0
    webkit_processes = 0
    detail: list[str] = []

    for pid in sorted(tree):
        name = comm(pid)
        if name.startswith("WebKit"):
            webkit_processes += 1
        process_root = roots.get(pid)
        seen = set()
        for path in maps(pid):
            if path in seen:
                continue
            seen.add(path)
            if path.startswith("/opt/openidea-webkit/"):
                prefix_leaks.append(f"{pid} {name}: {path}")
                continue
            if path.startswith("/dev/") or path.startswith("/memfd:") or path.startswith("/SYSV"):
                continue
            if "/gconv/" in path or "/locale/" in path:
                host_files += 1
                continue
            if process_root and path.startswith(process_root + "/"):
                bundled_files += 1
                basename = os.path.basename(path)
                providers[basename].add(path)
                continue
            if process_root and os.path.realpath(path).startswith(expected + "/"):
                bundled_files += 1
                providers[os.path.basename(path)].add(os.path.realpath(path))
                continue
            if HOST_KERNEL.match(os.path.basename(path)) or HOST_MODULE.search(path):
                host_files += 1
                continue
            # A mapping from another extraction of the same AppImage is stale.
            if "/usr/lib/" in path or "/usr/libexec/" in path:
                foreign_roots.append(f"{pid} {name}: {path}")
            else:
                host_files += 1
            if os.path.basename(path) in BUNDLED:
                unexpected_host.append(f"{pid} {name}: {path}")

    failures = []
    if prefix_leaks:
        failures.append("the build-time prefix leaked into the runtime map")
    if foreign_roots:
        failures.append("a process mapped files from another AppImage extraction")
    if unexpected_host:
        failures.append("a bundled library was loaded from the host")

    singletons = {}
    for soname in SINGLETON:
        unique = providers.get(soname, set())
        singletons[soname] = len(unique)
        if len(unique) > 1:
            failures.append(f"{soname} has {len(unique)} providers")
        if len(unique) == 1:
            provider = next(iter(unique))
            if not os.path.realpath(provider).startswith(expected + "/"):
                failures.append(f"{soname} resolves outside the AppImage")
    if webkit_processes == 0:
        failures.append("no WebKit process is running")

    ui_env = environment(root)
    ld_path = ui_env.get("LD_LIBRARY_PATH", "")
    if os.path.realpath(ld_path) != os.path.join(expected, "usr/lib"):
        failures.append(f"LD_LIBRARY_PATH is {ld_path!r}, not the bundled usr/lib")

    print(
        "runtime-map: "
        f"bundle={expected} processes={len(tree)} webkit={webkit_processes} "
        f"bundled_files={bundled_files} host_files={host_files} "
        + " ".join(f"{name.removesuffix('.so.0').removesuffix('.so.6')}={count}" for name, count in singletons.items())
        + f" unexpected_host={len(unexpected_host)}"
    )
    for pid in sorted(tree):
        print(f"  pid={pid} comm={comm(pid)} exe={roots.get(pid) or '?'}")
    for soname, unique in sorted(providers.items()):
        if soname in SINGLETON:
            for path in sorted(unique):
                print(f"  {soname} -> {path}")
    for message in prefix_leaks + foreign_roots + unexpected_host:
        print(f"  FAIL {message}")
    for failure in failures:
        print(f"  FAIL {failure}")
    if failures:
        raise SystemExit(1)
    print("runtime-map: coherent; every bundled soname has one in-AppImage provider")


if __name__ == "__main__":
    main()
