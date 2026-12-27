#!/usr/bin/env python3
"""Lint of one huge package through Bazel, arms alternating on one machine.

lp.py SHAPE SIZE ROUNDS SERIES ARM...     SHAPE dart (SIZE tiles), aws, zulip (SIZE tiles)
SERIES: letters: c cold; b body edit; d declaration edit; e declaration edit in the dependency below; each after the one before.
ARM: NAME[:--flag[=value]...] of the lint worker.
"""
import collections, glob, gzip, hashlib, json, os, re, shutil, subprocess, sys, tarfile, threading, time, urllib.request
HERE = os.path.dirname(os.path.abspath(__file__)); RULES = os.environ["GITHUB_WORKSPACE"]; W = os.environ["RUNNER_TEMP"] + "/hm"
for d in ("tmp", "raw/logs", "ws"): os.makedirs(f"{W}/{d}", exist_ok=True)
with tarfile.open(HERE + "/src.tar.xz") as t: t.extractall(W, filter="data")
os.environ.update(HM=W, DART_SDK=W + "/dart-sdk", FE_SRC=W + "/fe"); sys.path.insert(0, HERE)
import hm
from hm import read, write
shape, n, rounds, series, arms = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], sys.argv[5:]
ws = f"{W}/ws/b"; HZ = os.sysconf("SC_CLK_TCK"); TOOL = "DartAnalyze"

def note(**row):
    print(json.dumps(row), flush=True); open(W + "/raw/rows.jsonl", "a").write(json.dumps(row) + "\n")

RC = f"import {RULES}/rules_dart/dart/consumer.bazelrc\nimport {RULES}/rules_dart/dart/%s\ncommon --curses=no --color=no --experimental_ui_max_stdouterr_bytes=-1 --lockfile_mode=off --repository_cache={W}/rc --repo_env=RULES_DART_TOOLS=source\nbuild --jobs=2 --loading_phase_threads=4 --worker_max_instances=1\nstartup --host_jvm_args=-Xmx3g\ncommon --worker_extra_flag=DartAnalyzeBig=--worker-timing --worker_extra_flag=DartAnalyze=--worker-timing --worker_extra_flag=DartAnalyzerSummaryBig=--worker-timing\n" % ("consumer_low_ram.bazelrc" if os.environ.get("CONF") == "low" else "consumer_big_module.bazelrc")
LOW = "low/lib/low.dart"
def low(k): write(f"{ws}/{LOW}", f"/// Below the huge package.\nclass Low {{\n  const Low(this.a);\n  final int a;\n  int get b => a + 1;\n}}\n\nclass LowOther{k} {{\n  int get c => {k};\n}}\n\nint lowOf(Low x{f', [int more = {k}]' if k else ''}) => x.a;\nint lowName{k}() => {k};\n")
def use_low(f):
    """The package uses the library below it in one file of the cycle."""
    s = read(f); at = [m.end() for m in re.finditer(r"^(import|export)\s[^;]*;", s, re.M)][-1]
    write(f, s[:at] + "\nimport 'package:low/low.dart' as hm_low;\n" + s[at:] + "\nint hmUseLow(hm_low.Low x) => hm_low.lowOf(x);\n")

def dart_ws(external):
    urllib.request.urlretrieve("https://storage.googleapis.com/dart-archive/channels/stable/release/3.14.4/sdk/dartsdk-linux-" + ("arm64" if os.uname().machine == "aarch64" else "x64") + "-release.zip", W + "/sdk.zip")
    subprocess.run(["unzip", "-q", W + "/sdk.zip", "-d", W], check=True); subprocess.run(["chmod", "-R", "u+rwX,+x", W + "/dart-sdk/bin"], check=True); os.remove(W + "/sdk.zip")
    write(ws + "/MODULE.bazel", f'''module(name = "hm")
bazel_dep(name = "ai_rules_dart", version = "1.8.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "{RULES}/rules_dart")
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.4")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "deps", lock = "//:pubspec.lock")
use_repo(pub, "deps")
''')
    write(ws + "/pubspec.yaml", "name: hm\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n" + "".join(f"  {p}: any\n" for p in external))
    subprocess.run([W + "/dart-sdk/bin/dart", "pub", "get"], cwd=ws, check=True); shutil.rmtree(ws + "/.dart_tool"); write(ws + "/.bazelversion", "9.3.0\n")
    build("dart_library", "@rules_dart//dart:defs.bzl", external)

def build(rule, where, external):
    lib = lambda name, deps: f'load("{where}", "{rule}")\n{rule}(name = "{name}", package_name = "{name}", language_version = "3.13", srcs = glob(["lib/**/*.dart"]), visibility = ["//visibility:public"], deps = [{", ".join(deps)}])\n'
    write(ws + "/big/BUILD.bazel", lib("big", ['"//low"'] + [f'"@deps//:{p}"' for p in external])); write(ws + "/low/BUILD.bazel", lib("low", [])); low(0)
    write(ws + "/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options")\nexports_files(["pubspec.lock"])\ndart_analysis_options(name = "options", src = "analysis_options.yaml")\ndart_analysis_config(name = "analysis_config", options = [":options"])\n')
    write(ws + "/analysis_options.yaml", "analyzer:\n  language:\n    strict-casts: false\nlinter:\n  rules: [avoid_print, prefer_final_locals]\n")

if shape == "dart":
    hm.dart_shape(ws, n); shutil.rmtree(ws + "/ext"); os.remove(ws + "/packages.json"); dart_ws(hm.EXTERNAL)
    edited = f"{ws}/big/lib/t0/front_end/src/base/ticker.dart"; user = f"{ws}/big/lib/t0/front_end/src/base/processed_options.dart"
elif shape == "aws":
    d = f"{W}/clone"; subprocess.run(["git", "clone", "-q", "--depth=1", "-c", "core.symlinks=false", "-c", "core.hooksPath=/dev/null", "https://github.com/agilord/aws_client.git", d], check=True)
    root = next(dp for dp, _, fs in os.walk(d) if "pubspec.yaml" in fs and re.search(r"^name:\s*aws_client\s*$", read(dp + "/pubspec.yaml"), re.M))
    m = re.search(r"^dependencies:\n((?:[ \t#].*\n|\n)+)", read(root + "/pubspec.yaml"), re.M); ext = re.findall(r"^  (\w+):", m[1], re.M)
    shutil.copytree(root + "/lib", ws + "/big/lib"); print("aws", subprocess.run(["git", "rev-parse", "HEAD"], cwd=d, capture_output=True, text=True).stdout, flush=True); shutil.rmtree(d)
    for f in hm.dart_files(ws + "/big"):
        s = read(f)
        if "package:aws_client/" in s: write(f, s.replace("package:aws_client/", "package:big/"))
    dart_ws(ext)
    c = [f for f in hm.dart_files(ws + "/big") if not re.search(r"^part of", read(f), re.M) and re.search(r"^import ", read(f), re.M)]
    edited = user = next(f for f in c if f.endswith("/shared.dart")) if any(f.endswith("/shared.dart") for f in c) else c[0]
else:
    os.makedirs(ws); g = lambda *a: subprocess.run(["git", *a], cwd=ws, check=True, capture_output=True)
    g("init", "-q"); g("fetch", "-q", "--depth=1", "https://github.com/zulip/zulip-flutter.git", "e7c106057a9cd0316581fae9fbd4be4c378277bf"); g("checkout", "-q", "FETCH_HEAD")
    o = RULES + "/real_apps/zulip/overlay"; ext = re.findall(r'"@deps//:(\w+)"', re.search(r'name = "lib".*?deps = (\[.*?\n    \]),', read(o + "/BUILD.bazel"), re.S)[1])
    for i in range(n):
        for f in hm.dart_files(ws + "/lib"): write(f"{ws}/big/lib/t{i}/{os.path.relpath(f, ws + '/lib')}", read(f).replace("package:zulip/", f"package:big/t{i}/"))
    for i in range(n): hm.ring(f"{ws}/big/lib/t{i}/model/store.dart", f"package:big/t{(i + 1) % n}/model/store.dart", "GlobalStore")
    write(ws + "/MODULE.bazel", f'''module(name = "hm")
bazel_dep(name = "ai_rules_dart", version = "1.9.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "{RULES}/rules_dart")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
local_path_override(module_name = "ai_rules_flutter", path = "{RULES}/rules_flutter")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.50.1")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
'''); write(ws + "/.bazelversion", read(RULES + "/rules_flutter/.bazelversion"))
    build("flutter_library", "@rules_flutter//flutter:defs.bzl", ext)
    write(ws + "/big/BUILD.bazel", read(ws + "/big/BUILD.bazel").replace('"3.13"', '"3.14"')); edited = f"{ws}/big/lib/t0/widgets/message_list.dart"; user = f"{ws}/big/lib/t0/model/store.dart"
print(subprocess.run("lscpu | grep -E 'Model name|per core|^CPU.s.'", shell=True, capture_output=True, text=True).stdout.replace("\n", " | "), flush=True)
use_low(user); files = hm.dart_files(ws + "/big"); print("files", len(files), "MB", round(hm.mb(files), 1), "cpus", os.cpu_count(), "edited", os.path.relpath(edited, ws), flush=True)

class Watch(threading.Thread):
    """Peak memory and processor time of the analyzer's processes, children among them, and their peak together."""
    def __init__(self): super().__init__(daemon=True); self.over = threading.Event(); self.p = {}; self.no = set(); self.sum = 0; self.start()
    def look(self):
        now = 0
        for p in os.listdir("/proc"):
            if not p.isdigit() or p in self.no: continue
            try:
                if p not in self.p:
                    if "analyzer_summary" not in open(f"/proc/{p}/cmdline").read(): self.no.add(p) if time.time() - os.stat("/proc/" + p).st_mtime > 2 else None; continue
                    self.p[p] = dict(hwm=0, cpu=0.0, first=None)
                s = open(f"/proc/{p}/status").read(); r = self.p[p]; r["hwm"] = max(r["hwm"], int(re.search(r"VmHWM:\s+(\d+)", s)[1]) >> 10); now += int(re.search(r"VmRSS:\s+(\d+)", s)[1]) >> 10
                f = open(f"/proc/{p}/stat").read().rsplit(")", 1)[1].split(); cpu = (int(f[11]) + int(f[12])) / HZ; r["first"] = cpu if r["first"] is None else r["first"]; r["cpu"] = cpu
            except (OSError, TypeError): continue
        self.sum = max(self.sum, now)
    def run(self):
        while not self.over.wait(0.05): self.look()
    def stop(self): self.over.set(); self.join(); return dict(together=self.sum, each=sorted((r["hwm"] for r in self.p.values()), reverse=True)[:9], cpu=round(sum(r["cpu"] - (r["first"] if r["first"] > 1 else 0) for r in self.p.values()), 1))

def bazel(*a):
    return subprocess.run(["bazel", "--nohome_rc", f"--output_base={W}/ob", *a], cwd=ws, capture_output=True, text=True)
LINT = ["build", "//big", "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze", "--@rules_dart//dart:analysis_config=//:analysis_config", "--output_groups=dart_analyze", "--keep_going", f"--profile={W}/raw/last.gz", "--slim_profile=false"]
seen = {}
def logs():
    out = []
    for f in sorted(glob.glob(f"{W}/ob/bazel-workers/*.log"), key=os.path.getmtime):
        out += [l.strip()[:900] for l in open(f, errors="replace") if l.startswith("LP ") or "timing" in l]; open(f, "w").close()
    return out
def lint(arm, what, key):
    w = Watch(); t = time.time(); r = bazel(*LINT); wall = round(time.time() - t, 2); m = w.stop(); text = r.stdout + r.stderr
    ev = json.load(gzip.open(W + "/raw/last.gz"))["traceEvents"]; act = collections.defaultdict(float)
    for e in ev:
        k = e.get("args", {}).get("mnemonic")
        if k and k.startswith(TOOL) and e.get("dur"): act[k] = round(max(act[k], e["dur"] / 1e6), 2)
    found = sorted(l for l in text.splitlines() if re.search(r"\.dart:\d+:\d+", l)); digest = hashlib.sha256("\n".join(found).encode()).hexdigest()[:16]; same = seen.setdefault(key, digest) == digest
    if not same or not act: write(f"{W}/raw/logs/{arm}-{key}.txt".replace(" ", "_"), text)
    line = logs(); note(arm=arm, what=what, key=key, wall=wall, act=dict(act), **m, found=len(found), digest=digest, same=same, code=r.returncode)
    for l in line: print("    ", l, flush=True); open(W + "/raw/lines.txt", "a").write(f"{arm} | {what} | {key} | {l}\n")
    if not act or "unhandled exception" in text or "analyzer failed on" in text: print("LOOK", text[-3000:], flush=True)
stored = {}
def bytes_of(arm):
    """The store on disk by entry (named by its key): do two workers write the same? Its kinds are told by size only."""
    now = {f: hashlib.sha256(open(f"{d}/{f}", "rb").read()).hexdigest() + f":{os.path.getsize(d + '/' + f)}" for d, _, fs in os.walk(f"{W}/ob/rules_dart_analysis_cache") for f in fs}
    was = stored.get(arm); stored[arm] = now
    if was: both = was.keys() & now.keys(); bad = [f for f in both if was[f] != now[f]]; size = lambda x: sum(int(now[f].split(":")[1]) for f in x) >> 20; note(bytes=arm, entries=[len(was), len(now)], both=len(both), both_mb=size(both), differ=len(bad), differ_mb=size(bad), same_size=sum(was[f].split(":")[1] == now[f].split(":")[1] for f in bad))
def configure(arm):
    name, *flags = arm.split(":"); write(ws + "/.bazelrc", RC + "".join(f"common --worker_extra_flag=DartAnalyze{b}={x}\n" for x in flags for b in ("Big", ""))); return name
clean = {f: read(f) for f in {edited, user}}
configure(arms[0]); t = time.time(); r = bazel(*LINT, "--worker_extra_flag=DartAnalyze=--worker-timing"); print("first", round(time.time() - t, 1), r.returncode, r.stderr[-1800:], flush=True); logs()
BIN = os.path.realpath(ws + "/bazel-bin")
began = time.time()
for i in range(rounds):
    order = arms if i % 2 == 0 else arms[::-1]
    for arm in order:
        for f, s in clean.items(): write(f, s)
        low(0); name = configure(arm); bazel("shutdown"); shutil.rmtree(f"{W}/ob/rules_dart_analysis_cache", ignore_errors=True)
        for f in glob.glob(BIN + "/big/*.analyzed*") + glob.glob(BIN + "/big/*analyze*"): shutil.rmtree(f) if os.path.isdir(f) and not os.path.islink(f) else os.path.lexists(f) and os.remove(f)
        k = 0; b = 0
        for at, x in enumerate(series):
            if x == "b": b += 1; hm.body_edit(edited, 100 + b)
            if x == "d": k += 1; hm.decl_edit(edited, 100 + k)
            if x == "e": k += 1; low(k)
            lint(name, {"c": "cold", "b": "body", "d": "decl", "e": "dep"}[x], f"{at}-{series[:at + 1]}")
        if os.environ.get("CONF") == "bytes": bazel("shutdown"); bytes_of(name)
    print("round", i, round(time.time() - began), "s", flush=True)
