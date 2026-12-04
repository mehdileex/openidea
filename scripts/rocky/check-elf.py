"""Check version requirements and loader resolution for the final AppImage."""
import os
import re
import subprocess
import sys
from pathlib import Path

asset, appdir = map(Path, sys.argv[1:])
libraries = appdir / "usr/lib"
env = dict(os.environ)
count = 0

for path in [asset, *appdir.rglob("*")]:
    if path.is_symlink():
        if not path.exists() or appdir not in path.resolve().parents:
            raise SystemExit(f"Broken or external symlink: {path}")
        continue
    if not path.is_file():
        continue
    with path.open("rb") as file:
        if file.read(4) != b"\x7fELF":
            continue
    count += 1
    versions = subprocess.check_output(["readelf", "-W", "-V", path], text=True)
    needs = versions.partition("Version needs section")[2]
    for symbol in re.findall(r"\bGLIBC_[\w.]+", needs):
        version = symbol.removeprefix("GLIBC_")
        if not re.fullmatch(r"\d+(?:\.\d+)+", version) or tuple(map(int, version.split("."))) > (2, 34):
            raise SystemExit(f"{path} requires {symbol}")
    dynamic = subprocess.check_output(["readelf", "-W", "-d", path], text=True)
    if re.search(r"\((?:RPATH|RUNPATH)\).*?\[.*?/(?:opt/(?:conda|openidea-webkit)|__w)/", dynamic):
        raise SystemExit(f"{path} retains a build-time loader path")
    if "(NEEDED)" not in dynamic:
        continue
    env["LD_LIBRARY_PATH"] = "" if path == asset else str(libraries)
    check = subprocess.run(["ldd", "-v", path], env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if check.returncode or "not found" in check.stdout:
        raise SystemExit(f"Unresolved loader dependencies for {path}:\n{check.stdout}")
    for soname in ("libstdc++.so.6", "libgcc_s.so.1"):
        for resolved in re.findall(rf"^\s*{re.escape(soname)} => (\S+)", check.stdout, re.M):
            if path != asset and Path(resolved).resolve() != (libraries / soname).resolve():
                raise SystemExit(f"{path} resolves {soname} outside the AppImage: {resolved}")

if count < 10:
    raise SystemExit(f"Expected an AppImage payload, found only {count} ELF files")
print(f"Checked {count} ELF files for glibc version and dynamic dependency resolution.")
