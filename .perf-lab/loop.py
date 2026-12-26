#!/usr/bin/env python3
"""Edits in turn through Bazel with lint on: instructions of each build (Bazel's server too) and the memory of all Dart workers together.

loop.py A+B FLAG,FLAG|today ...   shapes of te.py on the vm set; RULES: a checkout of the rules, whose compiler is replaced by arms/lean.
"""
import collections, glob, json, os, re, shutil, subprocess, sys, time
names, arms = sys.argv[1].split("+"), sys.argv[2:]; sys.argv = [sys.argv[0], "x"]
import te
from te import W, WS, P, read, write, dart_files, note
from workers import Watch, sample
import insn
ALL = insn.Counter()   # the Bazel server and its workers start below this process, so it counts them all
RULES = os.environ["RULES"]; ws = W + "/loop"; rules = W + "/rules-new"
shutil.copytree(RULES + "/rules_dart", rules + "/rules_dart", symlinks=True)
for f in ("module_compiler.dart", "module_lru.dart"): shutil.copyfile(f"{te.HERE}/arms/lean/{f}", f"{rules}/rules_dart/dart/private/tools/{f}")
for n in names:
    te.shape(n); q = P[n]; shutil.copytree(f"{WS}/{n}/lib", f"{ws}/{n}/lib"); direct = te.SETS[q["set"]]["direct"]
    write(f"{ws}/{n}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "{n}", package_name = "{n}", language_version = "{q["lv"]}", srcs = glob(["lib/**/*.dart"]), visibility = ["//visibility:public"], deps = [' + ", ".join(f'"@deps//:{p}"' for p in direct) + "])\n")
write(ws + "/bin/main.dart", "".join(f"import 'package:{n}/{P[n]['edits'][0]}' as {n};\n" for n in names) + "void main() {\n" + "".join(f"  print({n}.hmBody());\n" for n in names) + "}\n")
write(ws + "/pubspec.yaml", "name: hm\nenvironment:\n  sdk: ^3.13.0\ndependencies:\n" + "".join(f"  {p}: any\n" for p in direct))
subprocess.run([te.SDK + "/bin/dart", "pub", "get"], cwd=ws, check=True, stdout=subprocess.DEVNULL); shutil.rmtree(ws + "/.dart_tool")
write(ws + "/.bazelversion", "9.3.0\n"); write(ws + "/analysis_options.yaml", "analyzer:\n  errors:\n    todo: ignore\n  language:\n    strict-casts: false\nlinter:\n  rules: [prefer_final_locals]\n")
write(ws + "/BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options", "dart_binary")\nexports_files(["pubspec.lock"])\ndart_analysis_options(name = "options", src = "analysis_options.yaml")\ndart_analysis_config(name = "analysis_config", options = [":options"])\ndart_binary(name = "exe", main = "bin/main.dart", language_version = "3.13", deps = [' + ", ".join(f'"//{n}"' for n in names) + "])\n")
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
write(ws + "/.bazelrc", f"import {rules}/rules_dart/dart/consumer.bazelrc\ncommon --repo_env=RULES_DART_TOOLS=source --curses=no --color=no --lockfile_mode=off --repository_cache={W}/rc --worker_extra_flag=DartKernel=--worker-timing\n")
LINT = ["--aspects=@rules_dart//dart:analyze.bzl%dart_analyze", "--@rules_dart//dart:analysis_config=//:analysis_config", "--output_groups=+dart_analyze", "--keep_going"]
def bazel(*a): return subprocess.run(["bazel", "--nohome_rc", f"--output_base={W}/ob", *a], cwd=ws, capture_output=True, text=True)
N = [100]
def edit(n, k):
    N[0] += 1; f = f"{ws}/{n}/lib/{P[n]['edits'][k % len(P[n]['edits'])]}"; s, c = re.subn(r"return \d+ /\*HM\*/;", f"return {N[0]} /*HM*/;", read(f), count=1); assert c == 1; write(f, s)
def states():
    out = []
    for f in glob.glob(f"{W}/ob/bazel-workers/*DartKernel*.log"):
        for l in open(f, errors="replace"):
            m = re.search(r" timing //(\S+) total=(\d+)ms.* state=(\S+)", l)
            if m and m[1].split(":")[0] in names: out.append((m[1].split(":")[0], int(m[2]), m[3], (re.search(r"dropped=(\S+)", l) or [0, ""])[1]))
    return out
for i, a in enumerate(arms):
    flags = [] if a == "today" else [f"--worker_extra_flag=DartKernel={f}" for f in a.split(",")]
    bazel("shutdown"); shutil.rmtree(f"{W}/ob/bazel-workers", ignore_errors=True)
    for f in glob.glob(f"{W}/ob/rules_dart_analysis_cache*"): shutil.rmtree(f, ignore_errors=True)
    for n in names: f = f"{ws}/{n}/lib/{P[n]['edits'][3]}"; write(f, read(f) + f"\nint hmArm{i}() {{\n  return {i};\n}}\n")   # a declaration: everything of the package anew
    rows = []
    for k in range(9):
        if k: edit(names[(k - 1) % len(names)], k)
        w = Watch(); c = ALL.read(); r = bazel("build", "//:exe", *[f"//{n}" for n in names], *LINT, *flags); gi = (ALL.read() - c) / 1e9; w.stop()
        if r.returncode: print((r.stdout + r.stderr)[-3000:]); raise SystemExit("the build failed")
        rows.append(dict(step="clean" if not k else f"edit{k}", gi=round(gi, 2), peak=w.dart, rest=sample()[0]))
    time.sleep(36); idle = sample(); st = states()
    assert len(st) >= 10, ("the kernel compiles are not in the logs", st)
    later = [x["gi"] for x in rows[3:]]
    note(what="loop", arm=a, names=names, rows=rows, idle=idle, states=st)
    print(f"## {a} clean={rows[0]['gi']}Gi later={later}Gi peak={max(x['peak'][0] for x in rows)} idle={idle} kernel={[s[2] for s in st]}", flush=True)
bazel("shutdown")
