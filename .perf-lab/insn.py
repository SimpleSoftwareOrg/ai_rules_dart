#!/usr/bin/env python3
"""Count retired user-space instructions with perf_event_open; no perf tool needed.

insn.py CMD...            run CMD, print the instructions of it and all it starts.
Counter(pid=0)            in Python: count a process from now on, .read() gives the total so far;
                          threads and children started after that are included.
"""
import ctypes, os, struct, subprocess, sys

NR = {'x86_64': 298, 'aarch64': 241}[os.uname().machine]
libc = ctypes.CDLL(None, use_errno=True)


class Counter:
    def __init__(self, pid=0, on_exec=False, kernel=False):
        # perf_event_attr: type HARDWARE, size 128, config INSTRUCTIONS.
        flags = 1 << 1 | 1 << 5 | 1 << 6  # inherit, exclude_kernel, exclude_hv
        if kernel:
            flags ^= 1 << 4 | 1 << 5  # exclude_user in place of exclude_kernel
        if on_exec:
            flags |= 1 | 1 << 12  # disabled, enable_on_exec
        attr = struct.pack('IIQQQQQ', 0, 128, 1, 0, 0, 1 | 2, flags).ljust(128, b'\0')
        self.fd = libc.syscall(NR, attr, pid, -1, -1, 8)
        if self.fd < 0:
            e = ctypes.get_errno()
            raise OSError(e, os.strerror(e))

    def read(self):
        value, enabled, running = struct.unpack('QQQ', os.read(self.fd, 24))
        if enabled and running < enabled:
            raise RuntimeError(f'counter shared: ran {running} of {enabled} ns')
        return value


if __name__ == '__main__':
    c = Counter()
    r = subprocess.run(sys.argv[1:]).returncode
    print(f'{c.read()} instructions', file=sys.stderr)
    sys.exit(r)
