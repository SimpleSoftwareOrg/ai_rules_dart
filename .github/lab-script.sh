#!/bin/bash
set -euo pipefail
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 || true
export RULES="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
echo "RULES=$RULES PWD=$PWD"
export LAB="${RUNNER_TEMP:-/tmp}/lab"
mkdir -p "$LAB"

cat > "$LAB/verify_flag.py" <<'PY'
import collections, glob, gzip, json, os, re, shutil, subprocess, sys, threading, time
RULES, W = os.environ["RULES"], os.environ["LAB"]
WS, OB = RULES + "/rules_dart/e2e/zz", W + "/ob"
FLAG = "--modify_execution_info=DartCompile=+resources:memory:6000"
BZL = RULES + "/rules_dart/dart/private/dart_compile.bzl"
PLAIN = open(BZL).read()
AT = '        mnemonic = "DartCompile",\n'
assert PLAIN.count(AT) == 2

def booked_bzl(mb):
    return (
        PLAIN.replace(AT, "        resource_set = _lab_book,\n" + AT)
        + f'\ndef _lab_book(_os, _n):\n    return {{"cpu": 1, "memory": {mb}}}\n'
    )

def write(p, t):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        f.write(t)

def mem(key):
    return next(int(l.split()[1]) >> 10 for l in open("/proc/meminfo") if l.startswith(key + ":"))

class Watch(threading.Thread):
    def __init__(self):
        super().__init__(daemon=True)
        self.stop = False
        self.peak = {}
        self.top = 0
        self.at = {}
        self.low = 1 << 40
        self.max_gk = 0
        self.max_gs = 0
        self.max_big_gk = 0
        self.start()
    def run(self):
        while not self.stop:
            now = {}
            gk = gs = big_gk = 0
            for p in glob.glob("/proc/[0-9]*"):
                try:
                    cmd = open(p + "/cmdline").read().split("\0")
                    st = open(p + "/status").read()
                    rss_m = re.search(r"VmRSS:\s+(\d+)", st)
                    if not rss_m:
                        continue
                    rss = int(rss_m[1]) >> 10
                    all_ = " ".join(cmd)
                    prog = os.path.basename(cmd[0])
                    kind = (
                        "server" if "java" in prog or prog.startswith("bazel(") or "A-server" in cmd[0]
                        else None if "sandbox" in prog or "process-wrapper" in prog or prog in ("python3", "bash", "sh")
                        else "gen_snapshot" if prog.startswith("gen_snapshot")
                        else "worker" if "--persistent_worker" in cmd
                        else "gen_kernel" if "gen_kernel" in all_ and "app_jit" not in all_
                        else "wrapper" if "dart" in prog
                        else None
                    )
                    if kind:
                        k = f"{kind} {os.path.basename(p)}"
                        now[k] = rss
                        self.peak[k] = int(re.search(r"VmHWM:\s+(\d+)", st)[1]) >> 10
                        if kind == "gen_kernel":
                            gk += 1
                            if rss >= 400:
                                big_gk += 1
                        elif kind == "gen_snapshot":
                            gs += 1
                except (OSError, TypeError):
                    continue
            self.max_gk = max(self.max_gk, gk)
            self.max_gs = max(self.max_gs, gs)
            self.max_big_gk = max(self.max_big_gk, big_gk)
            free = mem("MemAvailable")
            s = sum(v for k, v in now.items() if not k.startswith("server"))
            if free < self.low:
                self.low = free
            if s > self.top:
                self.top, self.at = s, now
            time.sleep(0.05)

def package(name, mib, files, code, every, mark):
    each = int(mib * (1 << 20)) // files
    def cls(i, j):
        return f"class C{i}_{j} {{\n  final int a;\n  const C{i}_{j}(this.a);\n  int m(int x) {{\n    var s = a;\n    for (var i = 0; i < x; i++) {{\n      s += i * {j + 3} ^ x;\n      if (s > {i * 7 + j}) s -= x;\n    }}\n    return s + (n(s).length);\n  }}\n\n  String n(int x) => 'c{i}_{j} $x ${{a + x}}';\n}}\n"
    classes = max(1, int(each * code / 100 / (len(cls(100, 10)) + 24)))
    for i in range(files):
        to = [k for k in (2 * i + 1, 2 * i + 2) if k < files]
        s = (
            f"// {mark}\n"
            + "".join(f"import 'f{k}.dart';\n" for k in to)
            + f"int e{i}(int n) {{\n  var s = n;\n"
            + "".join(f"  s += C{i}_{j}(n).m(s);\n" for j in range(classes) if every)
            + "".join(f"  s += e{k}(s);\n" for k in to)
            + "  return s;\n}\n"
        )
        s += "".join(cls(i, j) for j in range(classes))
        write(f"{WS}/{name}/lib/f{i}.dart", s + ("// " + "x" * 96 + "\n") * max(0, (each - len(s) + 99) // 100))
    write(f"{WS}/{name}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "{name}", package_name = "{name}", srcs = glob(["lib/*.dart"]), visibility = ["//visibility:public"])\n')

def bazel(*a):
    return subprocess.run([os.environ.get("BAZEL", "bazel"), "--nohome_rc", f"--output_base={OB}", *a], cwd=WS, capture_output=True, text=True)

def workspace():
    shutil.rmtree(WS, ignore_errors=True)
    os.makedirs(WS)
    for f in ("MODULE.bazel", "pubspec.lock", "pubspec.yaml", ".bazelversion"):
        shutil.copy2(f"{RULES}/rules_dart/e2e/shared_test_part/{f}", WS)
    write(WS + "/BUILD.bazel", 'exports_files(["pubspec.lock"])\n')
    write(WS + "/warm/bin/main.dart", "void main() {\n  print(1);\n}\n")
    write(WS + "/warm/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "warm", main = "bin/main.dart")\n')

def rc(extra_rc=""):
    text = f"import {RULES}/rules_dart/dart/consumer.bazelrc\ncommon --repo_env=RULES_DART_TOOLS=source --curses=no --color=no --lockfile_mode=off --repository_cache={W}/rc\n"
    if extra_rc:
        text += extra_rc + "\n"
    write(WS + "/.bazelrc", text)

def analyze_profile(path):
    trace = json.load(gzip.open(path))["traceEvents"]
    cats = collections.Counter()
    by_cat = collections.defaultdict(list)
    for e in trace:
        if not e.get("dur"):
            continue
        args = e.get("args") or {}
        name = e.get("name", "")
        cat = e.get("cat", "")
        if args.get("mnemonic") == "DartCompile" or "Compiling Dart exe" in name or "linux-sandbox" in name:
            cats[cat] += 1
            by_cat[cat].append((e["ts"], e["ts"] + e["dur"], name))
    out = {}
    for cat, evs in by_cat.items():
        evs.sort()
        t0 = evs[0][0]
        ov = max(sum(a <= x < b for a, b, _ in evs) for x, _, _ in evs)
        tgt = [x for x in evs if "//b" in x[2]]
        tgt_ov = max((sum(a <= x < b for a, b, _ in tgt) for x, _, _ in tgt), default=0)
        out[cat] = dict(
            count=len(evs),
            overlap=ov,
            tgt_count=len(tgt),
            tgt_overlap=tgt_ov,
            spans=[(round((a - t0)/1e6, 1), round((b - t0)/1e6, 1), n[-25:]) for a, b, n in evs],
        )
    return out

def make_bins(arm):
    for d in glob.glob(WS + "/b[0-9]*"):
        shutil.rmtree(d)
    for b in range(4):
        names = [f"b{b}p{k}" for k in range(4)]
        for x in names:
            package(x, 2.5, 350, 50, True, f"4:4:10:1400:50:all {arm} {b}")
        write(f"{WS}/b{b}/bin/main.dart", "".join(f"import 'package:{x}/f0.dart' as {x};\n" for x in names) + f"void main(List<String> args) {{\n  print('{arm} {b}');\n" + "".join(f"  print({x}.e0(args.length));\n" for x in names) + "}\n")
        write(f"{WS}/b{b}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "b{b}", main = "bin/main.dart", deps = [' + ", ".join(f'"//{x}"' for x in names) + "])\n")

def run_arm(arm, bzl_text=PLAIN, extra_rc="", extra_flags=(), warm=True):
    write(BZL, bzl_text)
    rc(extra_rc)
    make_bins(arm)
    if warm:
        bazel("shutdown")
        t = bazel("build", "//warm", *extra_flags)
        if t.returncode:
            print(t.stdout[-2000:], t.stderr[-3000:])
            sys.exit(f"warm failed for {arm}")
    t0 = time.time()
    w = Watch()
    pfile = f"{W}/p_{arm}.gz"
    t = bazel("build", "//b0", "//b1", "//b2", "//b3", "--disk_cache=", "--remote_cache=", f"--profile={pfile}", "--slim_profile=false", "--norun_validations", *extra_flags)
    w.stop = True
    w.join()
    prof = analyze_profile(pfile)
    print(f"=== ARM {arm} exit={t.returncode} sec={time.time()-t0:.1f} top={w.top} low={w.low} max_gk={w.max_gk} max_big_gk={w.max_big_gk} max_gs={w.max_gs} ===", flush=True)
    print("  at_top:", {k: v for k, v in sorted(w.at.items()) if v >= 100}, flush=True)
    for cat, info in sorted(prof.items()):
        print(f"  prof[{cat}]: count={info['count']} ov={info['overlap']} tgt={info['tgt_count']} tgt_ov={info['tgt_overlap']} spans={info['spans']}", flush=True)
    if t.returncode:
        print(t.stderr[-2000:], flush=True)

workspace()
print("BAZEL VERSION:", bazel("version").stdout.strip().splitlines()[0], flush=True)
print("MEM:", mem("MemTotal"), "MB; 67%:", int(mem("MemTotal") * 0.67), "MB", flush=True)

# Run plain, flag (with explicit 10000 MB budget), and resource_set=6000 (with explicit 10000 MB budget)
run_arm("plain")
run_arm("flag_6000_b10000", extra_rc=f"common {FLAG}", extra_flags=("--local_resources=memory=10000",))
run_arm("book_6000_b10000", bzl_text=booked_bzl(6000), extra_flags=("--local_resources=memory=10000",))

# Also test re-running //b0..//b3 after plain WITHOUT rebuilding warm, with FLAG only
run_arm("flag_cached_test_plain", warm=True)
rc(f"common {FLAG}")
pfile = f"{W}/p_flag_after_plain.gz"
w = Watch()
t0 = time.time()
t = bazel("build", "//b0", "//b1", "//b2", "//b3", "--disk_cache=", "--remote_cache=", f"--profile={pfile}", "--slim_profile=false", "--norun_validations", "--local_resources=memory=10000")
w.stop = True
w.join()
prof = analyze_profile(pfile)
print(f"=== ARM flag_after_plain exit={t.returncode} sec={time.time()-t0:.1f} top={w.top} low={w.low} max_gk={w.max_gk} max_big_gk={w.max_big_gk} max_gs={w.max_gs} ===", flush=True)
print("  at_top:", {k: v for k, v in sorted(w.at.items()) if v >= 100}, flush=True)
print("  stderr_tail:", t.stderr.splitlines()[-10:], flush=True)
for cat, info in sorted(prof.items()):
    print(f"  prof[{cat}]: count={info['count']} ov={info['overlap']} tgt={info['tgt_count']} tgt_ov={info['tgt_overlap']} spans={info['spans']}", flush=True)

# Also check bazel-bin exe timestamps & build with --strategy=DartCompile=local? No, just test aquery + local_resources=memory=10000 with FLAG
aq = bazel("aquery", 'mnemonic("DartCompile", //b0)', "--output=text")
print("aquery_flag:", [l.strip() for l in aq.stdout.splitlines() if "ExecutionInfo" in l or "Mnemonic:" in l], flush=True)

# Quick test with Bazel's --local_resources=memory=10000 and NO consumer.bazelrc modification, using --modify_execution_info=DartCompile=+resources:memory:6000 directly on a clean build
# Also test a tiny Toy genrule or check if `resources:memory:6000` is read with `linux-sandbox`!
run_arm("flag_6000_local_strat", extra_rc=f"common {FLAG}", extra_flags=("--local_resources=memory=10000", "--strategy=DartCompile=local"))

bazel("shutdown")
write(BZL, PLAIN)
print("ALL RIGHT", flush=True)
PY
python3 -u "$LAB/verify_flag.py"
