"""Set AppImage paths in WebKit at source level, retaining native fallbacks."""
from pathlib import Path


def replace(filename, old, new):
    path = Path("Source/WebKit") / filename
    source = path.read_text()
    if source.count(old) != 1:
        raise SystemExit(f"{path}: expected one match for {old!r}")
    path.write_text(source.replace(old, new))


replace(
    "Shared/glib/ProcessExecutablePathGLib.cpp",
    '    return FileSystem::pathByAppendingComponent(FileSystem::stringFromFileSystemRepresentation(PKGLIBEXECDIR), processName);',
    '    if (const char* appDir = g_getenv("OPENIDEA_APPDIR")) {\n'
    '        auto dir = FileSystem::pathByAppendingComponent(FileSystem::stringFromFileSystemRepresentation(appDir), "usr/libexec/webkit2gtk-4.1"_s);\n'
    '        return FileSystem::pathByAppendingComponent(dir, processName);\n'
    '    }\n'
    '    return FileSystem::pathByAppendingComponent(FileSystem::stringFromFileSystemRepresentation(PKGLIBEXECDIR), processName);',
)

launcher = "UIProcess/Launcher/glib/BubblewrapLauncher.cpp"
replace(
    launcher,
    "    addExtraPaths(launchOptions.extraSandboxPaths, sandboxArgs);",
    '    const char* appDir = g_getenv("OPENIDEA_APPDIR");\n'
    '    if (appDir)\n'
    '        bindIfExists(sandboxArgs, appDir);\n'
    '    auto proxyPath = GUniquePtr<char>(appDir ? g_build_filename(appDir, "usr", "bin", "xdg-dbus-proxy", nullptr) : g_strdup(DBUS_PROXY_EXECUTABLE));\n'
    "    addExtraPaths(launchOptions.extraSandboxPaths, sandboxArgs);",
)
replace(launcher, '"--ro-bind", DBUS_PROXY_EXECUTABLE, DBUS_PROXY_EXECUTABLE,', '"--ro-bind", proxyPath.get(), proxyPath.get(),')
replace(
    launcher,
    "    Vector<CString> bwrapArgs = {\n        BWRAP_EXECUTABLE,",
    '    auto bwrapPath = GUniquePtr<char>(appDir ? g_build_filename(appDir, "usr", "bin", "bwrap", nullptr) : g_strdup(BWRAP_EXECUTABLE));\n'
    "    Vector<CString> bwrapArgs = {\n        bwrapPath.get(),",
)
replace(
    "UIProcess/Launcher/glib/XDGDBusProxy.cpp",
    "    Vector<CString> args = {\n        DBUS_PROXY_EXECUTABLE,",
    '    const char* appDir = g_getenv("OPENIDEA_APPDIR");\n'
    '    auto proxyPath = GUniquePtr<char>(appDir ? g_build_filename(appDir, "usr", "bin", "xdg-dbus-proxy", nullptr) : g_strdup(DBUS_PROXY_EXECUTABLE));\n'
    "    Vector<CString> args = {\n        proxyPath.get(),",
)
