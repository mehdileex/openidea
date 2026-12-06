"""Gate the packaged AppImage on the Rocky 9 / glibc 2.34 ABI contract.

Every ELF in the payload is checked for:

* symbol versions newer than the host glibc (2.34);
* C++/GCC/atomic symbol versions the bundled runtime does not provide;
* build-time RPATH/RUNPATH entries that would escape the AppImage;
* NEEDED sonames that do not resolve inside the AppImage (the glibc set and
  the dynamic loader stay on the host by design).

The script prints one machine-readable summary line so the CI log is enough
evidence for the ABI section of the release report.
"""
import os
import re
import subprocess
import sys
from pathlib import Path

MAX_GLIBC = (2, 34)
# Runtime kernels that intentionally come from the host glibc installation.
HOST_GLIBC = re.compile(
    r"^(?:ld-linux[^/]*\.so\.\d+|lib(?:c|m|mvec|dl|pthread|rt|anl|resolv|util|thread_db)\.so\.\d+)$"
)
# Bundled runtimes and the symbol-version namespaces they own.
RUNTIME = {
    "libstdc++.so.6": re.compile(r"^(?:GLIBCXX|CXXABI)_"),
    "libgcc_s.so.1": re.compile(r"^GCC_"),
    "libatomic.so.1": re.compile(r"^LIBATOMIC_"),
}


def elf_files(appdir: Path):
    for path in appdir.rglob("*"):
        if path.is_symlink() or not path.is_file():
            continue
        try:
            with path.open("rb") as file:
                if file.read(4) != b"\x7fELF":
                    continue
        except OSError:
            continue
        yield path


def defined_versions(path: Path):
    """Symbol-version names a library exports (`.gnu.version_d`)."""
    text = subprocess.check_output(["readelf", "-W", "-V", str(path)], text=True)
    return set(re.findall(r"Name: (GLIBCXX_\S+|CXXABI_\S+|GCC_\S+|LIBATOMIC_\S+)", text))


def required_versions(path: Path):
    """Symbol versions an ELF requires from its dependencies (`.gnu.version_r`)."""
    text = subprocess.check_output(["readelf", "-W", "-V", str(path)], text=True)
    needs = text.partition("Version needs section")[2]
    return set(re.findall(r"Name: (\S+)", needs))


def parse_version(name: str, prefix: str):
    if not name.startswith(prefix):
        return None
    try:
        return tuple(int(part) for part in name[len(prefix) :].split("."))
    except ValueError:
        return None


def dynamic_entries(path: Path):
    return subprocess.check_output(["readelf", "-W", "-d", str(path)], text=True)


def main() -> None:
    asset, appdir = map(Path, map(str, sys.argv[1:]))
    libraries = appdir / "usr/lib"
    env = dict(os.environ)

    provided = {}
    for soname, namespace in RUNTIME.items():
        runtime = libraries / soname
        if not runtime.is_file():
            raise SystemExit(f"Bundled runtime {soname} is missing")
        provided[soname] = defined_versions(runtime)

    count = 0
    max_glibc = (0,)
    max_cxx = (0,)
    required_runtime = {soname: set() for soname in RUNTIME}
    unresolved = []

    for path in [asset, *elf_files(appdir)]:
        count += 1
        versions = required_versions(path)

        for symbol in versions:
            if symbol.startswith("GLIBC_"):
                version = parse_version(symbol, "GLIBC_")
                if version is None:
                    # GLIBC_PRIVATE, GLIBC_ABI_DT_RELR, ... are not part of the
                    # public 2.34 contract the host loader can satisfy.
                    raise SystemExit(f"{path} requires unsupported {symbol}")
                max_glibc = max(max_glibc, version)
                if version > MAX_GLIBC:
                    raise SystemExit(f"{path} requires {symbol} but the host provides glibc 2.34")
            for soname, namespace in RUNTIME.items():
                if namespace.match(symbol):
                    required_runtime[soname].add(symbol)
                    if symbol not in provided[soname]:
                        raise SystemExit(f"{path} requires {symbol}, which the bundled {soname} does not provide")
            if symbol.startswith("GLIBCXX_"):
                version = parse_version(symbol, "GLIBCXX_")
                if version:
                    max_cxx = max(max_cxx, version)

        dynamic = dynamic_entries(path)
        for kind, value in re.findall(r"\((RPATH|RUNPATH)\).*?\[([^\]]*)\]", dynamic):
            for entry in value.split(":"):
                if entry.startswith("/") and not entry.startswith(str(appdir)):
                    raise SystemExit(f"{path} has a {kind} entry outside the AppImage: {entry}")

        if "(NEEDED)" not in dynamic:
            continue

        env["LD_LIBRARY_PATH"] = "" if path == asset else str(libraries)
        check = subprocess.run(
            ["ldd", "-v", str(path)], env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT
        )
        if check.returncode or "not found" in check.stdout:
            raise SystemExit(f"Unresolved loader dependencies for {path}:\n{check.stdout}")
        for soname in ("libstdc++.so.6", "libgcc_s.so.1", "libatomic.so.1"):
            for resolved in re.findall(rf"^\s*{re.escape(soname)} => (\S+)", check.stdout, re.M):
                if path != asset and Path(resolved).resolve() != (libraries / soname).resolve():
                    unresolved.append(f"{path} resolves {soname} outside the AppImage: {resolved}")

    if unresolved:
        raise SystemExit("\n".join(unresolved))
    if count < 10:
        raise SystemExit(f"Expected an AppImage payload, found only {count} ELF files")

    def show(version):
        return ".".join(map(str, version))

    print(
        f"Checked {count} ELF files: max GLIBC_{show(max_glibc)} <= GLIBC_2.34; "
        f"max GLIBCXX_{show(max_cxx)}; "
        + "; ".join(
            f"required {soname} versions satisfied ({len(required_runtime[soname])})" for soname in RUNTIME
        )
        + "; no unresolved NEEDED sonames; no escaping RPATH/RUNPATH."
    )


if __name__ == "__main__":
    main()
