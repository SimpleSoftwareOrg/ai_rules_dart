#!/usr/bin/env python3
"""Four packages of about 100 MB and a library on all of them: memory of all processes in a clean build with lint, through Bazel.

four.py ARM...   ARM: default | big (packages from 50 MB in the one-worker pools) | FLAG,FLAG (more Bazel flags)
RULES: a checkout of the rules.
"""
import collections, glob, json, os, re, shutil, subprocess, sys, threading, time
sys.argv, arms = [sys.argv[0], "turn", "x", "1"], sys.argv[1:]
import te
from te import W, WS, P, read, write, dart_files, note
RULES = os.environ["RULES"]; ws = W + "/four"
SOURCE = "--repo_env=RULES_DART_TOOLS=source"
LINT = ["--aspects=@rules_dart//dart:analyze.bzl%dart_analyze", "--@rules_dart//dart:analysis_config=//:analysis_config", "--output_groups=+dart_analyze", "--keep_going"]

def packages():
    te.aws("aws")   # fetches it; the four parts leave out a quarter of the services each
    direct = te.AWS_DEPS["direct"]; src = W + "/aws/lib"; tops = [f for f in dart_files(src) if os.path.dirname(f) == src]; names = []
    for i in range(4):
        n = f"p{i}"; todo, seen = [f for k, f in enumerate(tops) if k % 4 != i], set(); names.append(n)
        while todo:
            f = todo.pop()
            if f in seen or not os.path.exists(f): continue
            seen.add(f); s = read(f)
            for u in re.findall(r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""", s, re.M) + re.findall(r"""if\s*\([^)]*\)\s*['"]([^'"]+)['"]""", s):
                if u.startswith("package:aws_client/"): todo.append(f"{src}/{u[19:]}")
                elif ":" not in u: todo.append(os.path.normpath(os.path.join(os.path.dirname(f), u)))
        for f in seen: write(f"{ws}/{n}/lib{f[len(src):]}", read(f))
        te.rename(f"{ws}/{n}/lib", "aws_client", n); fs = dart_files(f"{ws}/{n}/lib"); print("package", n, len(fs), "files", round(sum(map(os.path.getsize, fs)) / 1e6, 1), "MB", flush=True)
        ext = ", ".join(f'"@deps//:{p}"' for p in direct)
        write(f"{ws}/{n}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "{n}", package_name = "{n}", language_version = "3.5", srcs = glob(["lib/**/*.dart"]), visibility = ["//visibility:public"], deps = [{ext}])\n')
    picks = {n: next((os.path.relpath(f, f"{ws}/{n}/lib"), m[1]) for f in dart_files(f"{ws}/{n}/lib") if (m := re.search(r"^class ([A-Z]\w*)\b(?!<)", read(f), re.M)) and not re.search(r"^part of", read(f), re.M)) for n in names}
    write(ws + "/top/lib/top.dart", "".join(f"import 'package:{n}/{f}' as {n};\n" for n, (f, _) in picks.items()) + "List<Type> top() => [" + ", ".join(f"{n}.{c}" for n, (_, c) in picks.items()) + "];\n")
    write(ws + "/top/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "top", package_name = "top", language_version = "3.13", srcs = ["lib/top.dart"], visibility = ["//visibility:public"], deps = [' + ", ".join(f'"//{n}"' for n in names) + "])\n")
    write(ws + "/pubspec.yaml", "name: hm\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n" + "".join(f"  {p}: any\n" for p in direct))
    subprocess.run([te.SDK + "/bin/dart", "pub", "get"], cwd=ws, check=True, stdout=subprocess.DEVNULL); shutil.rmtree(ws + "/.dart_tool")
    write(ws + "/.bazelversion", "9.3.0\n"); write(ws + "/analysis_options.yaml", "analyzer:\n  errors:\n    todo: ignore\n  language:\n    strict-casts: false\nlinter:\n  rules: [prefer_final_locals]\n")
    write(ws + "/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options", "dart_binary")\nexports_files(["pubspec.lock"])\ndart_analysis_options(name = "options", src = "analysis_options.yaml")\ndart_analysis_config(name = "analysis_config", options = [":options"])\ndart_binary(name = "exe", main = "bin/main.dart", language_version = "3.13", deps = ["//top"])\n')
    write(ws + "/bin/main.dart", "import 'package:top/top.dart';\nvoid main() {\n  print(top().length);\n}\n")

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
                if rss < 30 or not re.search(r"bazel|dart|A-server", cmd) or "four.py" in cmd: continue
                k = kind(cmd); by[k] += rss; count[k] += 1; self.one[k] = max(self.one[k], rss)
            m = {l.split(":")[0]: int(l.split()[1]) for l in open("/proc/meminfo")}; self.machine = max(self.machine, (m["MemTotal"] - m["MemAvailable"]) >> 10)
            full = {k: (v, count[k]) for k, v in by.most_common()}; total = sum(by.values()); dart = sum(v for k, v in by.items() if k.startswith("Dart"))
            if total > self.top[0]: self.top = (total, full)
            if dart > self.dart[0]: self.dart = (dart, full)
            time.sleep(0.15)
    def stop(self): self.over = True; self.join()

def bazel(rules, *a): return subprocess.run(["bazel", "--nohome_rc", f"--output_base={W}/ob", *a], cwd=ws, capture_output=True, text=True)

packages(); done = set()
for i, a in enumerate(arms):
    rules = f"{W}/rules-{'big' if a.startswith('big') else 'default'}"
    if rules not in done:
        done.add(rules); shutil.copytree(RULES + "/rules_dart", rules + "/rules_dart", symlinks=True)
        if a.startswith("big"):
            for f, k in (("dart_kernel", "BIG_MODULE_MIN_SOURCES = 2048"), ("dart_analyzer_summary", "BIG_ANALYSIS_MIN_SOURCES = 2048")):
                p = f"{rules}/rules_dart/dart/private/{f}.bzl"; s = read(p); assert s.count("\n" + k) == 1; write(p, s.replace("\n" + k, "\n" + k.replace("2048", "500")))
    write(ws + "/MODULE.bazel", f'''module(name = "hm")
bazel_dep(name = "ai_rules_dart", version = "1.8.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "{rules}/rules_dart")
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.4")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "deps", lock = "//:pubspec.lock")
use_repo(pub, "deps")
''')
    write(ws + "/.bazelrc", f"import {rules}/rules_dart/dart/consumer.bazelrc\ncommon {SOURCE} --curses=no --color=no --experimental_ui_max_stdouterr_bytes=-1 --lockfile_mode=off --repository_cache={W}/rc --disk_cache=\n")
    more = [f for f in a.split(",") if f.startswith("--")]
    # The tools and the outside packages first: the same build of a workspace whose four packages are empty would need them too.
    write(ws + "/small/lib/small.dart", f"import 'package:http/http.dart' as http;\nint small() => {i + 1};\nType client() => http.Client;\n"); write(ws + "/small/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "small", package_name = "small", language_version = "3.5", srcs = ["lib/small.dart"], deps = ["@deps//:http"])\n'); write(ws + "/small/BUILD.bazel", read(ws + "/small/BUILD.bazel").replace('"dart_library")', '"dart_binary", "dart_library")') + 'dart_binary(name = "main", main = "main.dart", language_version = "3.5", deps = [":small"])\n'); write(ws + "/small/main.dart", "import 'package:small/small.dart';\nvoid main() {\n  print(small());\n}\n")
    r = bazel(rules, "build", "//small", "//small:main", *LINT, *more); print("tools", r.returncode, (r.stdout + r.stderr)[-1500:] if r.returncode else "", flush=True)
    bazel(rules, "shutdown")
    for f in glob.glob(f"{W}/ob/rules_dart_analysis_cache*"): shutil.rmtree(f, ignore_errors=True)
    for n in range(4): f = sorted(dart_files(f"{ws}/p{n}/lib"))[0]; write(f, read(f) + f"\n// arm {i}\n")   # every package anew
    for f in glob.glob(f"{ws}/p*/BUILD.bazel"): write(f, read(f) + f"# {i}\n")
    w = Watch(); t = time.time(); r = bazel(rules, "build", "//:exe", "//top", "//p0", "//p1", "//p2", "//p3", *LINT, *more, f"--profile={W}/raw/{i}.gz", "--slim_profile=false"); wall = time.time() - t; w.stop()
    text = r.stdout + r.stderr; procs = re.findall(r"INFO: (\d+ processes?:.*)", text)
    import gzip
    ev = json.load(gzip.open(f"{W}/raw/{i}.gz"))["traceEvents"]; by = collections.defaultdict(list)
    for e in ev:
        k = e.get("args", {}).get("mnemonic")
        if k and e.get("dur"): by[k].append(e["dur"] / 1e6)
    write(f"{W}/raw/{i}.txt", text)
    assert any(k.startswith("DartKernel") and v for k, v in by.items()), "no kernel compile"
    note(what="four", arm=a, order=i, exit=r.returncode, wall=round(wall, 1), peak_all=w.top, peak_dart=w.dart, largest=w.one, machine=w.machine, processes=procs[-1:], mnemonics={k: (len(v), round(sum(v), 1), round(max(v), 1)) for k, v in sorted(by.items(), key=lambda x: -sum(x[1]))[:12]})
    if r.returncode: print("tail", "\n".join(l for l in text.splitlines() if "ERROR" in l or "error" in l)[:1500], flush=True)
    bazel(rules, "shutdown")
