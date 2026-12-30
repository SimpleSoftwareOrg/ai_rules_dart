#!/bin/bash
set -euo pipefail
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 || true
export RULES="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
echo "RULES=$RULES PWD=$PWD"
export LAB="${RUNNER_TEMP:-/tmp}/lab"
mkdir -p "$LAB"

cat > "$LAB/flag_and_book.py" <<'PY'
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
        self.low_at = {}
        self.swap0 = self.swap = mem("SwapTotal") - mem("SwapFree")
        self.over = False
        self.start()
    def run(self):
        while not self.stop:
            now = {}
            for p in glob.glob("/proc/[0-9]*"):
                try:
                    cmd = open(p + "/cmdline").read().split("\0")
                    st = open(p + "/status").read()
                    rss = re.search(r"VmRSS:\s+(\d+)", st)
                    if not rss:
                        continue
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
                        now[k] = int(rss[1]) >> 10
                        self.peak[k] = int(re.search(r"VmHWM:\s+(\d+)", st)[1]) >> 10
                except (OSError, TypeError):
                    continue
            free = mem("MemAvailable")
            s = sum(v for k, v in now.items() if not k.startswith("server"))
            if free < self.low:
                self.low, self.low_at = free, now
            if s > self.top:
                self.top, self.at = s, now
            self.swap = max(self.swap, mem("SwapTotal") - mem("SwapFree"))
            if free < 500 and not self.over and os.environ.get("GITHUB_ACTIONS"):
                self.over = True
                print("free memory under 500 MB: the build is ended here", flush=True)
                subprocess.run(["pkill", "-KILL", "-x", "gen_snapshot"])
                subprocess.run(["pkill", "-KILL", "-f", "gen_kernel|persistent_worker"])
                subprocess.run(["pkill", "-INT", "-x", "bazel"])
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

def profile_compiles(path):
    try:
        trace = json.load(gzip.open(path))["traceEvents"]
    except Exception as e:
        print("no profile:", e, flush=True)
        return [], []
    all_ev = [
        (e["ts"], e["ts"] + e["dur"], e.get("name", ""))
        for e in trace
        if e.get("dur") and (e.get("args") or {}).get("mnemonic") == "DartCompile" and e.get("cat") == "action processing"
    ]
    tgt_ev = [x for x in all_ev if "//b" in x[2]]
    return all_ev, tgt_ev

def max_overlap(ev):
    return max((sum(a <= x < b for a, b, _ in ev) for x, _, _ in ev), default=0)

def run_one(shape, arm, bzl_text=PLAIN, extra_rc="", extra_flags=()):
    b_, n, mib, files, code, use = shape.split(":")
    b_, n, mib, files, code = int(b_), int(n), float(mib), int(files), int(code)
    write(BZL, bzl_text)
    rc(extra_rc)
    for d in glob.glob(WS + "/b[0-9]*"):
        shutil.rmtree(d)
    for b in range(b_):
        names = [f"b{b}p{k}" for k in range(n)]
        for x in names:
            package(x, mib / n, files // n, code, use == "all", f"{shape} {arm} {b}")
        write(f"{WS}/b{b}/bin/main.dart", "".join(f"import 'package:{x}/f0.dart' as {x};\n" for x in names) + f"void main(List<String> args) {{\n  print('{shape} {arm} {b}');\n" + "".join(f"  print({x}.e0(args.length));\n" for x in names) + "}\n")
        write(f"{WS}/b{b}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "b{b}", main = "bin/main.dart", deps = [' + ", ".join(f'"//{x}"' for x in names) + "])\n")
    bazel("shutdown")
    t = bazel("build", "//warm")
    if t.returncode:
        print(t.stdout[-3000:], t.stderr[-5000:])
        sys.exit("warm-up failed")
    t0 = time.time()
    w = Watch()
    pfile = f"{W}/p_{arm}.gz"
    t = bazel("build", *[f"//b{b}" for b in range(b_)], "--disk_cache=", "--remote_cache=", f"--profile={pfile}", "--slim_profile=false", "--norun_validations", *extra_flags)
    w.stop = True
    w.join()
    all_ev, tgt_ev = profile_compiles(pfile)
    kinds = collections.defaultdict(list)
    for k, v in w.peak.items():
        kinds[k.split()[0]].append(v)
    print(json.dumps(dict(
        shape=shape,
        arm=arm,
        exit=t.returncode,
        over=w.over,
        peaks_mb={k: sorted(v, reverse=True)[:4] for k, v in kinds.items()},
        together_mb=w.top,
        least_free_mb=w.low,
        swap_grew_mb=w.swap - w.swap0,
        compile_side_by_side=max_overlap(all_ev),
        target_side_by_side=max_overlap(tgt_ev),
        compiles=len(all_ev),
        target_compiles=len(tgt_ev),
        minutes=round((time.time() - t0) / 60, 1),
    )), flush=True)
    if t.returncode and not w.over:
        print(t.stdout[-1500:], t.stderr[-3000:])
        sys.exit("build failed")
    return b_

print("machine", os.uname().machine, os.cpu_count(), "CPUs, MemTotal", mem("MemTotal"), "MB, swap", mem("SwapTotal"), "MB; Bazel's budget is 67 %:", int(mem("MemTotal") * 0.67), "MB", flush=True)
workspace()
print("bazel_version:", bazel("--version").stdout.strip(), flush=True)

# 1. Plain 4x10 MB (baseline concurrency)
run_one("4:4:10:1400:50:all", "plain")

# 2. Check rekey & aquery with `common --modify_execution_info=DartCompile=+resources:memory:6000`
rc(f"common {FLAG}")
q = bazel("query", "//warm")
print("query_with_common_rc:", json.dumps(dict(exit=q.returncode, stderr_tail=q.stderr.splitlines()[-5:])), flush=True)
p_rekey = f"{W}/p_rekey_common.gz"
t = bazel("build", "//b0", "//b1", "//b2", "//b3", "--disk_cache=", "--remote_cache=", f"--profile={p_rekey}", "--slim_profile=false", "--norun_validations")
all_rk, tgt_rk = profile_compiles(p_rekey)
print("rekey_common_rc:", json.dumps(dict(exit=t.returncode, compiles=len(all_rk), target_compiles=len(tgt_rk), stderr_tail=t.stderr.splitlines()[-8:])), flush=True)

# aquery plain vs common rc
rc("")
aq_plain = bazel("aquery", 'mnemonic("DartCompile", //b0)', "--output=text")
print("aquery_plain:", json.dumps(dict(exit=aq_plain.returncode, lines=[l.strip() for l in aq_plain.stdout.splitlines() if "ExecutionInfo" in l or "Mnemonic:" in l])), flush=True)
rc(f"common {FLAG}")
aq_flag = bazel("aquery", 'mnemonic("DartCompile", //b0)', "--output=text")
print("aquery_common_rc:", json.dumps(dict(exit=aq_flag.returncode, lines=[l.strip() for l in aq_flag.stdout.splitlines() if "ExecutionInfo" in l or "Mnemonic:" in l])), flush=True)

# 3. Real concurrency with `common --modify_execution_info=DartCompile=+resources:memory:6000`
run_one("4:4:10:1400:50:all", "common_flag_6000", extra_rc=f"common {FLAG}")

# 4. Real concurrency with `resource_set` bookings (3700 MB and 6000 MB)
run_one("4:4:10:1400:50:all", "book_3700", bzl_text=booked_bzl(3700))
run_one("4:4:10:1400:50:all", "book_6000", bzl_text=booked_bzl(6000))

bazel("shutdown")
write(BZL, PLAIN)
print("ALL RIGHT", flush=True)
PY
python3 -u "$LAB/flag_and_book.py"
