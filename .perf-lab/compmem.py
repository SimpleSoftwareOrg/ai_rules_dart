#!/usr/bin/env python3
"""compmem.py SHAPE... : peak memory of each step of made-up dart_binary programs in the exe mode.

A shape is BINARIES:PACKAGES:MB:FILES:CODE:all|little (MB MiB of source in FILES files over PACKAGES packages for each
program, CODE percent of the bytes code, the rest comments; the program calls all of its classes or none).
Arms: plain, book (BOOK MB for each DartCompile, by hand). RULES: checkout, LAB: work folder."""
import gzip, collections, glob, json, os, re, shutil, subprocess, sys, threading, time
RULES, W = os.environ["RULES"], os.environ["LAB"]; os.makedirs(W, exist_ok=True)
WS, OB, ROUNDS = RULES + "/rules_dart/e2e/zz", W + "/ob", int(os.environ.get("ROUNDS", 2)); ARMS = os.environ.get("ARMS", "plain").split(); BOOK = int(os.environ.get("BOOK", 6000))
BZL = RULES + "/rules_dart/dart/private/dart_compile.bzl"; PLAIN = open(BZL).read(); at = '        mnemonic = "DartCompile",\n'; assert PLAIN.count(at) == 2
BOOKED = PLAIN.replace(at, "        resource_set = _lab_book,\n" + at) + f'\ndef _lab_book(_os, _n):\n    return {{"cpu": 1, "memory": {BOOK}}}\n'
def write(p, t): os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "w").write(t)
def mem(key): return next(int(l.split()[1]) >> 10 for l in open("/proc/meminfo") if l.startswith(key + ":"))
class Watch(threading.Thread):
    """Every 0.05 s: the peak (VmHWM) of each process of the compile, all of them at one moment, free memory, swap."""
    def __init__(self):
        super().__init__(daemon=True); self.stop = False; self.peak = {}; self.top = 0; self.at = {}; self.low = 1 << 40; self.low_at = {}; self.swap0 = self.swap = mem("SwapTotal") - mem("SwapFree"); self.over = False; self.start()
    def run(self):
        while not self.stop:
            now = {}
            for p in glob.glob("/proc/[0-9]*"):
                try:
                    cmd = open(p + "/cmdline").read().split("\0"); st = open(p + "/status").read(); rss = re.search(r"VmRSS:\s+(\d+)", st)
                    if not rss: continue
                    all_ = " ".join(cmd); prog = os.path.basename(cmd[0])
                    kind = ("server" if "java" in prog or prog.startswith("bazel(") or "A-server" in cmd[0] else None if "sandbox" in prog or "process-wrapper" in prog or prog in ("python3", "bash", "sh")
                            else "gen_snapshot" if prog.startswith("gen_snapshot") else "worker" if "--persistent_worker" in cmd else "gen_kernel" if "gen_kernel" in all_ and "app_jit" not in all_ else "wrapper" if "dart" in prog else None)
                    if kind: k = f"{kind} {os.path.basename(p)}"; now[k] = int(rss[1]) >> 10; self.peak[k] = int(re.search(r"VmHWM:\s+(\d+)", st)[1]) >> 10
                except (OSError, TypeError): continue
            free = mem("MemAvailable"); s = sum(v for k, v in now.items() if not k.startswith("server"))
            if free < self.low: self.low, self.low_at = free, now
            if s > self.top: self.top, self.at = s, now
            self.swap = max(self.swap, mem("SwapTotal") - mem("SwapFree"))
            if free < 500 and not self.over and os.environ.get("GITHUB_ACTIONS"):   # never on a shared machine
                self.over = True; print("free memory under 500 MB: the build is ended here", flush=True); subprocess.run(["pkill", "-KILL", "-x", "gen_snapshot"]); subprocess.run(["pkill", "-KILL", "-f", "gen_kernel|persistent_worker"]); subprocess.run(["pkill", "-INT", "-x", "bazel"])
            time.sleep(0.05)
def package(name, mib, files, code, every, mark):
    each = int(mib * (1 << 20)) // files
    def cls(i, j): return f"class C{i}_{j} {{\n  final int a;\n  const C{i}_{j}(this.a);\n  int m(int x) {{\n    var s = a;\n    for (var i = 0; i < x; i++) {{\n      s += i * {j + 3} ^ x;\n      if (s > {i * 7 + j}) s -= x;\n    }}\n    return s + (n(s).length);\n  }}\n\n  String n(int x) => 'c{i}_{j} $x ${{a + x}}';\n}}\n"
    classes = max(1, int(each * code / 100 / (len(cls(100, 10)) + 24)))   # 24: its call. No closures: thousands of them in one place make the whole-program step slow
    for i in range(files):   # each file imports two others, so that nothing is deep
        to = [k for k in (2 * i + 1, 2 * i + 2) if k < files]
        s = f"// {mark}\n" + "".join(f"import 'f{k}.dart';\n" for k in to) + f"int e{i}(int n) {{\n  var s = n;\n" + "".join(f"  s += C{i}_{j}(n).m(s);\n" for j in range(classes) if every) + "".join(f"  s += e{k}(s);\n" for k in to) + "  return s;\n}\n"
        s += "".join(cls(i, j) for j in range(classes)); write(f"{WS}/{name}/lib/f{i}.dart", s + ("// " + "x" * 96 + "\n") * max(0, (each - len(s) + 99) // 100))
    write(f"{WS}/{name}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "{name}", package_name = "{name}", srcs = glob(["lib/*.dart"]), visibility = ["//visibility:public"])\n')
def bazel(*a): return subprocess.run([os.environ.get("BAZEL", "bazel"), "--nohome_rc", f"--output_base={OB}", *a], cwd=WS, capture_output=True, text=True)
def workspace():
    shutil.rmtree(WS, ignore_errors=True); os.makedirs(WS)
    for f in ("MODULE.bazel", "pubspec.lock", "pubspec.yaml", ".bazelversion"): shutil.copy2(f"{RULES}/rules_dart/e2e/shared_test_part/{f}", WS)
    write(WS + "/BUILD.bazel", 'exports_files(["pubspec.lock"])\n'); write(WS + "/warm/bin/main.dart", "void main() {\n  print(1);\n}\n"); write(WS + "/warm/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "warm", main = "bin/main.dart")\n')
def rc(arm): write(WS + "/.bazelrc", f"import {RULES}/rules_dart/dart/consumer.bazelrc\ncommon --repo_env=RULES_DART_TOOLS=source --curses=no --color=no --lockfile_mode=off --repository_cache={W}/rc\n"); write(BZL, BOOKED if arm == "book" else PLAIN)
def main():
    print("machine", os.uname().machine, os.cpu_count(), "CPUs, MemTotal", mem("MemTotal"), "MB, swap", mem("SwapTotal"), "MB; Bazel's budget is 67 %:", int(mem("MemTotal") * 0.67), "MB", flush=True); workspace()
    for shape in sys.argv[1:]:
        b_, n, mib, files, code, use = shape.split(":"); b_, n, mib, files, code = int(b_), int(n), float(mib), int(files), int(code)
        for r in range(ROUNDS):
            for arm in ARMS if r % 2 == 0 else ARMS[::-1]:
                rc(arm); [shutil.rmtree(d) for d in glob.glob(WS + "/b[0-9]*")]
                for b in range(b_):
                    names = [f"b{b}p{k}" for k in range(n)]; [package(x, mib / n, files // n, code, use == "all", f"{shape} {arm} {r} {b}") for x in names]
                    write(f"{WS}/b{b}/bin/main.dart", "".join(f"import 'package:{x}/f0.dart' as {x};\n" for x in names) + f"void main(List<String> args) {{\n  print('{shape} {arm} {r} {b}');\n" + "".join(f"  print({x}.e0(args.length));\n" for x in names) + "}\n")
                    write(f"{WS}/b{b}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "b{b}", main = "bin/main.dart", deps = [' + ", ".join(f'"//{x}"' for x in names) + "])\n")
                bazel("shutdown"); t = bazel("build", "//warm")
                if t.returncode: print(t.stdout[-3000:], t.stderr[-5000:]); sys.exit("warm-up failed")
                t0 = time.time(); w = Watch(); t = bazel("build", *[f"//b{b}" for b in range(b_)], "--disk_cache=", "--remote_cache=", f"--profile={W}/p.gz", "--slim_profile=false", "--norun_validations"); w.stop = True; w.join()
                try: trace = json.load(gzip.open(W + "/p.gz"))["traceEvents"]
                except Exception as e: trace = []; print("no profile:", e)
                ev = [(e["ts"], e["ts"] + e["dur"]) for e in trace if e.get("dur") and (e.get("args") or {}).get("mnemonic") == "DartCompile" and e.get("cat") == "action processing"]
                kinds = collections.defaultdict(list); [kinds[k.split()[0]].append(v) for k, v in w.peak.items()]
                dill = sorted((os.path.getsize(f) >> 20 for f in glob.glob(f"{OB}/execroot/_main/bazel-out/*/bin/b*/*.dill")), reverse=True); exe = [os.path.getsize(f) >> 20 for f in glob.glob(f"{WS}/bazel-bin/b[0-9]*/b*") if os.path.isfile(f) and os.access(f, os.X_OK) and os.path.getsize(f) > 1 << 20]
                print(json.dumps(dict(shape=shape, arm=arm, round=r, exit=t.returncode, over=w.over, peaks_mb={k: sorted(v, reverse=True)[:4] for k, v in kinds.items()}, together_mb=w.top, at_top={k: v for k, v in w.at.items() if v > 150}, least_free_mb=w.low, at_least_free={k: v for k, v in w.low_at.items() if v > 150}, swap_grew_mb=w.swap - w.swap0, compile_side_by_side=max((sum(a <= x < b for a, b in ev) for x, _ in ev), default=0), compiles=len(ev), minutes=round((time.time() - t0) / 60, 1), dill_mb=dill[:4], exe_mb=exe[:4])), flush=True)
                if t.returncode and not w.over: print(t.stdout[-1500:], t.stderr[-3000:]); sys.exit("build failed")
    bazel("shutdown"); write(BZL, PLAIN); print("ALL RIGHT", flush=True)
main()
