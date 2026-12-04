"""Copy the dependency closure of the executables, libraries and plugins in an AppDir."""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

appdir = Path(sys.argv[1]).resolve()
libdir = appdir / "usr/lib"
env = dict(os.environ)
env["LD_LIBRARY_PATH"] = f"{libdir}:{env['LD_LIBRARY_PATH']}"
# Keep the kernel-facing runtime and loader from the target glibc installation.
host_glibc = re.compile(
    r"^(?:ld-linux[^/]*\.so\.\d+|lib(?:c|m|mvec|dl|pthread|rt|anl|resolv|util|thread_db)\.so\.\d+)$"
)
mapping = re.compile(r"^\s*(\S+)\s+=>\s+(/.+?)\s+\(", re.MULTILINE)
libraries = {}
for path in appdir.rglob("*"):
    if path.is_symlink() or not path.is_file():
        continue
    with path.open("rb") as file:
        if file.read(4) != b"\x7fELF":
            continue
    dynamic = subprocess.check_output(["readelf", "-W", "-d", path], text=True)
    if "(NEEDED)" not in dynamic:
        continue
    result = subprocess.run(["ldd", path], env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode or "not found" in result.stdout:
        raise SystemExit(f"Cannot resolve {path}:\n{result.stdout}")
    for soname, source in mapping.findall(result.stdout):
        if host_glibc.fullmatch(soname):
            continue
        resolved = Path(source).resolve(strict=True)
        previous = libraries.setdefault(soname, resolved)
        if previous != resolved:
            raise SystemExit(f"{soname} resolves to both {previous} and {resolved}")
    if re.search(r"\((?:RPATH|RUNPATH)\).*?\[.*?/opt/openidea-webkit/", dynamic):
        subprocess.run(["patchelf", "--remove-rpath", path], check=True)

for soname, source in sorted(libraries.items()):
    dest = libdir / soname
    if dest.resolve() != source:
        shutil.copy2(source, dest)
print(f"Resolved {len(libraries)} library SONAMEs from the staged runtime.")
