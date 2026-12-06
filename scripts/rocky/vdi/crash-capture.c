/*
 * Best-effort crash capture for WebKitGTK on a locked-down VDI.
 *
 * Load with LD_PRELOAD. The constructor runs in every process that inherits
 * the preload, including WebKit's bwrap-sandboxed children. On a fatal signal
 * the handler writes a header, a backtrace (module + offset even for stripped
 * binaries), /proc/self/status, /proc/self/limits and /proc/self/maps to the
 * inherited stderr and/or OPENIDEA_CRASH_LOG, then re-raises so the core dump
 * still happens.
 *
 * Writing to inherited stderr works inside the sandbox (bwrap preserves fd 2);
 * the file path is an extra channel for the unsandboxed UI process. Nothing is
 * sent over the network and no host state is modified.
 *
 * Build (x86_64 EL9): gcc -O2 -g -fPIC -shared -fno-omit-frame-pointer \
 *   -o crash-capture.so crash-capture.c
 */
#define _GNU_SOURCE
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

/* async-signal-safe wrappers; no stdio, no malloc on the critical path */
static void raw_write(int fd, const void *data, size_t size) {
    const char *cursor = data;
    while (size > 0) {
        ssize_t written = (ssize_t)syscall(SYS_write, fd, cursor, size);
        if (written <= 0) {
            return;
        }
        cursor += written;
        size -= (size_t)written;
    }
}

static void raw_text(int fd, const char *text) {
    raw_write(fd, text, strlen(text));
}

static void raw_number(int fd, long value) {
    char buffer[32];
    size_t index = sizeof(buffer);
    int negative = value < 0;
    unsigned long magnitude = negative ? (unsigned long)(-value) : (unsigned long)value;
    if (magnitude == 0) {
        buffer[--index] = '0';
    }
    while (magnitude > 0) {
        buffer[--index] = (char)('0' + (magnitude % 10));
        magnitude /= 10;
    }
    if (negative) {
        buffer[--index] = '-';
    }
    raw_write(fd, buffer + index, sizeof(buffer) - index);
}

static const char *signal_name(int signal_number) {
    switch (signal_number) {
        case SIGABRT: return "SIGABRT";
        case SIGBUS: return "SIGBUS";
        case SIGSEGV: return "SIGSEGV";
        case SIGILL: return "SIGILL";
        case SIGFPE: return "SIGFPE";
        case SIGSYS: return "SIGSYS";
        case SIGTRAP: return "SIGTRAP";
        default: return "signal";
    }
}

static int crash_fd = -1;

static void dump_file(int fd, const char *path, size_t limit) {
    int file = (int)syscall(SYS_openat, AT_FDCWD, path, O_RDONLY | O_CLOEXEC);
    if (file < 0) {
        return;
    }
    raw_text(fd, "\n--- ");
    raw_text(fd, path);
    raw_text(fd, " ---\n");
    char buffer[4096];
    size_t total = 0;
    while (total < limit) {
        ssize_t count = (ssize_t)syscall(SYS_read, file, buffer, sizeof(buffer));
        if (count <= 0) {
            break;
        }
        size_t chunk = (size_t)count;
        if (chunk > limit - total) {
            chunk = limit - total;
        }
        raw_write(fd, buffer, chunk);
        total += chunk;
    }
    syscall(SYS_close, file);
}

static void on_fatal_signal(int signal_number, siginfo_t *info, void *context) {
    (void)context;
    int fd = crash_fd >= 0 ? crash_fd : STDERR_FILENO;
    raw_text(fd, "\n=== openidea crash-capture ===\n");
    raw_text(fd, "signal=");
    raw_text(fd, signal_name(signal_number));
    raw_text(fd, " number=");
    raw_number(fd, signal_number);
    raw_text(fd, " pid=");
    raw_number(fd, (long)getpid());
    raw_text(fd, " tid=");
    raw_number(fd, (long)syscall(SYS_gettid));
    if (info) {
        raw_text(fd, " fault_address=0x");
        char hex[2 * sizeof(void *) + 1];
        size_t index = sizeof(hex) - 1;
        hex[index] = '\0';
        unsigned long address = (unsigned long)info->si_addr;
        if (address == 0) {
            hex[--index] = '0';
        }
        while (address > 0 && index > 0) {
            unsigned digit = address & 0xf;
            hex[--index] = (char)(digit < 10 ? '0' + digit : 'a' + digit - 10);
            address >>= 4;
        }
        raw_text(fd, hex + index);
    }
    raw_text(fd, "\n");

    void *frames[96];
    int count = backtrace(frames, (int)(sizeof(frames) / sizeof(frames[0])));
    raw_text(fd, "backtrace:\n");
    backtrace_symbols_fd(frames, count, fd);

    dump_file(fd, "/proc/self/status", 16 * 1024);
    dump_file(fd, "/proc/self/limits", 8 * 1024);
    dump_file(fd, "/proc/self/maps", 2 * 1024 * 1024);
    raw_text(fd, "=== end openidea crash-capture ===\n");

    signal(signal_number, SIG_DFL);
    syscall(SYS_tgkill, getpid(), (pid_t)syscall(SYS_gettid), signal_number);
}

static void install(int signal_number) {
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_sigaction = on_fatal_signal;
    action.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESETHAND;
    sigemptyset(&action.sa_mask);
    sigaction(signal_number, &action, NULL);
}

__attribute__((constructor)) static void openidea_crash_capture_init(void) {
    const char *path = getenv("OPENIDEA_CRASH_LOG");
    if (path && *path) {
        crash_fd = (int)syscall(
            SYS_openat, AT_FDCWD, path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    }
    if (crash_fd < 0) {
        crash_fd = (int)syscall(SYS_dup, STDERR_FILENO);
    }

    static char altstack[64 * 1024];
    stack_t stack;
    memset(&stack, 0, sizeof(stack));
    stack.ss_sp = altstack;
    stack.ss_size = sizeof(altstack);
    sigaltstack(&stack, NULL);

    install(SIGABRT);
    install(SIGBUS);
    install(SIGSEGV);
    install(SIGILL);
    install(SIGFPE);
    install(SIGSYS);
    install(SIGTRAP);
}
