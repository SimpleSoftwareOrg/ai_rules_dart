"""What the processes of a Bazel build hold: all Dart workers together, by pool."""
import collections, glob, os, re, threading, time

def kind(cmd):
    if "A-server.jar" in cmd: return "bazel server"
    for w in cmd.split():
        b = os.path.basename(w)
        if re.search(r"module_compiler", b): return "DartKernelBig" if "--keep-module-min-sources=256" in cmd else "DartKernel"
        if re.search(r"analy", b): return "DartAnalyze*"
        if re.search(r"kernel_link|format|import_check|layering", b): return b[:30]
    return "other"

class Watch(threading.Thread):
    """The memory of all processes together (PSS where it can be read, else RSS), and what holds it at the highest point."""
    def __init__(self): super().__init__(daemon=True); self.over = False; self.top = (0, {}); self.dart = (0, {}); self.one = collections.Counter(); self.machine = 0; self.start()
    def run(self):
        while not self.over:
            by, count = collections.Counter(), collections.Counter()
            for p in glob.glob("/proc/[0-9]*"):
                try:
                    cmd = open(p + "/cmdline").read().replace("\0", " "); rss = int(re.search(r"VmRSS:\s+(\d+)", open(p + "/status").read())[1]) >> 10
                except (OSError, TypeError): continue
                if rss < 30 or not re.search(r"bazel|dart|A-server", cmd) or ".perf-lab" in cmd: continue
                k = kind(cmd); by[k] += rss; count[k] += 1; self.one[k] = max(self.one[k], rss)
            m = {l.split(":")[0]: int(l.split()[1]) for l in open("/proc/meminfo")}; self.machine = max(self.machine, (m["MemTotal"] - m["MemAvailable"]) >> 10)
            full = {k: (v, count[k]) for k, v in by.most_common()}; total = sum(by.values()); dart = sum(v for k, v in by.items() if k.startswith("Dart"))
            if total > self.top[0]: self.top = (total, full)
            if dart > self.dart[0]: self.dart = (dart, full)
            time.sleep(0.15)
    def stop(self): self.over = True; self.join()


def sample():
    """The Dart workers now: (MB together, by pool)."""
    w = Watch.__new__(Watch); by, count = collections.Counter(), collections.Counter()
    for p in glob.glob("/proc/[0-9]*"):
        try: cmd = open(p + "/cmdline").read().replace("\0", " "); rss = int(re.search(r"VmRSS:\s+(\d+)", open(p + "/status").read())[1]) >> 10
        except (OSError, TypeError): continue
        if rss < 30 or ".perf-lab" in cmd: continue
        k = kind(cmd)
        if k.startswith("Dart"): by[k] += rss; count[k] += 1
    return sum(by.values()), {k: (v, count[k]) for k, v in by.items()}
