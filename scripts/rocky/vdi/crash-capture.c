/*
 * Best-effort renderer crash capture. The diagnostic mounts this file with
 * the private AppImage extraction and records through inherited stderr.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <ucontext.h>
#include <unistd.h>

/* async-signal-safe wrappers; no stdio, no malloc on the critical path */
static void raw_write(int fd, const void *data, size_t size) {
    const char *cursor = data;
    while (size > 0) {
        ssize_t written = (ssize_t)syscall(SYS_write, fd, cursor, size);
        if (written < 0 && errno == EINTR) {
            continue;
        }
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
    unsigned long magnitude = negative ? 0UL - (unsigned long)value : (unsigned long)value;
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

static void raw_address(int fd, unsigned long address) {
    char hex[2 * sizeof(address)];
    size_t index = sizeof(hex);
    do {
        hex[--index] = "0123456789abcdef"[address & 0xf];
        address >>= 4;
    } while (address > 0);
    raw_text(fd, "0x");
    raw_write(fd, hex + index, sizeof(hex) - index);
}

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
    const int fd = STDERR_FILENO;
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
        raw_text(fd, " signal_code=");
        raw_number(fd, info->si_code);
        if (info->si_code > 0 && signal_number != SIGABRT) {
            raw_text(fd, " fault_address=");
            raw_address(fd, (unsigned long)info->si_addr);
        }
    }
    if (context) {
        const ucontext_t *machine = context;
        raw_text(fd, " rip=");
        raw_address(fd, (unsigned long)machine->uc_mcontext.gregs[REG_RIP]);
    }
    raw_text(fd, "\n");

    // Record the program counter and map before attempting the best-effort unwind.
    dump_file(fd, "/proc/self/status", 16 * 1024);
    dump_file(fd, "/proc/self/limits", 8 * 1024);
    dump_file(fd, "/proc/self/maps", 2 * 1024 * 1024);

    void *frames[96];
    raw_text(fd, "backtrace:\n");
    int count = backtrace(frames, (int)(sizeof(frames) / sizeof(frames[0])));
    backtrace_symbols_fd(frames, count, fd);
    raw_text(fd, "=== end openidea crash-capture ===\n");

    // JavaScriptCore may call this handler through its own signal dispatcher.
    // Restore the default explicitly before re-raising through the kernel.
    struct sigaction action = { .sa_handler = SIG_DFL };
    sigemptyset(&action.sa_mask);
    if (sigaction(signal_number, &action, NULL) != 0 || raise(signal_number) != 0) {
        _exit(128 + signal_number);
    }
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
    char executable[4096];
    ssize_t length = readlink("/proc/self/exe", executable, sizeof(executable) - 1);
    if (length < 0 || length >= (ssize_t)sizeof(executable) - 1) {
        return;
    }
    executable[length] = '\0';
    const char *basename = strrchr(executable, '/');
    if (!basename || strcmp(basename + 1, "WebKitWebProcess") != 0) {
        return;
    }

    // Resolve lazy libgcc/unwinder dependencies during normal execution.
    void *warmup[1];
    backtrace(warmup, 1);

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

    raw_text(STDERR_FILENO, "openidea crash-capture ready: WebKitWebProcess pid=");
    raw_number(STDERR_FILENO, (long)getpid());
    raw_text(STDERR_FILENO, "\n");
}
