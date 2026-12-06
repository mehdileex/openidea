"""Sample CPU and RSS of a process and all of its descendants.

Usage: measure.py <pid> [seconds]

Prints one line:
  pids=<n> rss_kib=<n> cpu_percent_of_one_core=<f>

`cpu_percent_of_one_core` is averaged over the sampling interval, so an idle
application reports ~0 rather than the lifetime average `ps` shows.
"""
import os
import sys
import time

root = int(sys.argv[1])
seconds = float(sys.argv[2]) if len(sys.argv) > 2 else 10.0
ticks = os.sysconf("SC_CLK_TCK")


def tree() -> list[int]:
    parents = {}
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        try:
            with open(f"/proc/{name}/stat", "rb") as file:
                # The command name is in parentheses and may contain spaces.
                fields = file.read().rsplit(b")", 1)[1].split()
            parents[int(name)] = int(fields[1])
        except (OSError, IndexError, ValueError):
            continue
    found = []
    for pid in parents:
        current = pid
        while current > 1:
            if current == root:
                found.append(pid)
                break
            current = parents.get(current, 1)
    return found


def sample() -> tuple[int, int, int]:
    cpu = rss = count = 0
    for pid in tree():
        try:
            with open(f"/proc/{pid}/stat", "rb") as file:
                fields = file.read().rsplit(b")", 1)[1].split()
            cpu += int(fields[11]) + int(fields[12])
            with open(f"/proc/{pid}/status") as file:
                for line in file:
                    if line.startswith("VmRSS:"):
                        rss += int(line.split()[1])
            count += 1
        except (OSError, IndexError, ValueError):
            continue
    return cpu, rss, count


before, _, _ = sample()
time.sleep(seconds)
after, rss, count = sample()
percent = (after - before) / ticks / seconds * 100
print(f"pids={count} rss_kib={rss} cpu_percent_of_one_core={percent:.1f}")
