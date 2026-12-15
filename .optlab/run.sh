#!/usr/bin/env bash
# Does an AOT program compiled in fastbuild crash? The rules add --inlining_depth_threshold=0 to gen_snapshot there.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$SCR/w"; BB="common --lockfile_mode=off --noshow_progress"
mk() { # a user's workspace on main's rules: programs over a lock of 104 packages
  mkdir -p "$W"; cp "$BASE/rules_dart/e2e/build_runner/pubspec.lock" "$W/"; echo 9.3.0 >"$W/.bazelversion"
  printf 'startup --output_base=%s.ob\ncommon --repository_cache=%s\n%s\n' "$W" "$RC" "$BB" >"$W/.bazelrc"
  cat >"$W/MODULE.bazel" <<EOM
module(name = "lab")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "$BASE/rules_dart")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "h0", lock = "//:pubspec.lock")
use_repo(pub, "h0")
EOM
  echo "void main() => print('hello ok');" >"$W/hello.dart"
  echo "import 'package:analyzer/dart/analysis/utilities.dart'; void main() { final r = parseString(content: 'class A { int f() => 1; }'); print('\${r.unit.declarations.length} ok'); }" >"$W/parse.dart"
  echo "import 'package:dart_style/dart_style.dart'; void main() => print(DartFormatter(languageVersion: DartFormatter.latestLanguageVersion).format('void main(){print(1);}') + 'ok');" >"$W/style.dart"
  echo "import 'package:yaml/yaml.dart'; void main() => print('\${loadYaml('a: [1, 2]')} ok');" >"$W/yaml.dart"
  cat >"$W/resolve.dart" <<'D'
import 'dart:io';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
Future<void> main(List<String> args) async {
  final d = Directory.systemTemp.createTempSync();
  final f = File('${d.path}/a.dart')..writeAsStringSync('int f(int a) => a + 1; void main() { f(2); }');
  final c = AnalysisContextCollection(includedPaths: [f.path], sdkPath: args.single);
  final r = await c.contextFor(f.path).currentSession.getResolvedUnit(f.path) as ResolvedUnitResult;
  print('${r.diagnostics.length} ok');
}
D
  { echo 'load("@rules_dart//dart:defs.bzl", "dart_binary")'; echo 'exports_files(["pubspec.lock"])'
    python3 - <<'P'
for n,d in (("hello",[]),("parse",["analyzer"]),("style",["dart_style"]),("yaml",["yaml"]),("resolve",["analyzer"])):
    for m,a in (("exe","exe"),("aot","aot-snapshot")):
        for s,l in (("",True),("_src",False)):
            print(f'dart_binary(name = "{n}_{m}{s}", main = "{n}.dart", compile_mode = "{a}", link_modules = {l}, deps = {["@h0//:"+x for x in d]})'.replace("'",'"'))
P
  } >"$W/BUILD.bazel"; cat "$W/BUILD.bazel"
  (cd "$W" && last 2 bazel build --nobuild //... && last 3 bazel run //:hello_exe)
}
users() { # every program, in the three compilation modes
  local m n s rc sdk; cd "$W"; sdk="$(bazel info output_base)/external/$(ls "$(bazel info output_base)/external" | grep -E '\+dart_linux-x64$' | head -1)"; ls "$sdk/bin" | head -20; cat "$sdk/version"
  for m in fastbuild opt; do last 2 bazel build -c $m //... ; for n in hello parse style yaml resolve; do for s in exe exe_src aot aot_src; do rc=0
    x="$(bazel cquery -c $m --output=files "//:${n}_$s" 2>/dev/null | head -1)"
    case $s in exe*) timeout 60 "./$x" "$sdk" >"$SCR/o" 2>&1 || rc=$? ;; *) timeout 60 "$sdk/bin/dartaotruntime" "./$x" "$sdk" >"$SCR/o" 2>&1 || rc=$? ;; esac
    say "$m ${n}_$s: exit $rc, $(tail -1 "$SCR/o" | cut -c1-120)"; done; done; done
}
runner() { # the generated runner, with gen_snapshot called by hand on its kernel
  local m rc sdk d f k; cd "$HEAD/rules_dart/e2e/build_runner"; echo "$BB" >.bazelrc.user
  last 3 bazel build @pub_deps//build_runner:runner; d="$(bazel info output_base)"; sdk="$d/external/$(ls "$d/external" | grep -E '\+dart_linux-x64$' | head -1)"
  bazel aquery --output=text 'mnemonic("DartCompile", @pub_deps//build_runner:runner)' 2>/dev/null | grep -A40 "Command Line" | head -60
  k="$(find -L bazel-out/k8-fastbuild/bin -name 'runner*.dill' -size +1M | head -1)"; ls -la "$k" "$sdk"/bin/utils | head -40
  f="$(find -L bazel-out/k8-fastbuild/bin -name 'runner*.aot' -o -name 'runner.snapshot' | head -1)"; echo "snapshot: $f"
  echo '{}' >"$SCR/in"; rc=0; "$sdk/bin/dartaotruntime" "$f" --persistent_worker </dev/null >"$SCR/o" 2>&1 || rc=$?; say "the runner as the rules build it in fastbuild: exit $rc $(tail -2 "$SCR/o" | cut -c1-200)"
  for g in "$sdk"/bin/utils/gen_snapshot*; do for m in "" "--inlining_depth_threshold=0" "--inlining_depth_threshold=1" "--inlining_depth_threshold=2" "--optimization_level=2" "--optimization_level=2 --inlining_depth_threshold=0"; do rc=0
    "$g" --deterministic --snapshot_kind=app-aot-elf --elf="$SCR/x.aot" $m "$k" >"$SCR/o" 2>&1 || { say "$(basename "$g") '$m': does not compile: $(tail -1 "$SCR/o" | cut -c1-150)"; continue; }
    for r in "$sdk"/bin/dartaotruntime*; do rc=0; timeout 60 "$r" "$SCR/x.aot" --persistent_worker </dev/null >"$SCR/o" 2>&1 || rc=$?; say "$(basename "$g") '$m', $(basename "$r"): $(stat -c %s "$SCR/x.aot") bytes, exit $rc $(tail -1 "$SCR/o" | cut -c1-150)"; done; done; done
  "$sdk/bin/utils/$(ls "$sdk/bin/utils" | grep gen_snapshot | head -1)" --snapshot_kind=app-aot-elf --elf="$SCR/x.aot" --inlining_depth_threshold=0 "$k" || true
  command -v gdb >/dev/null && gdb -batch -ex run -ex bt -ex 'x/6i $pc' -ex 'info registers' --args "$sdk/bin/dartaotruntime" "$SCR/x.aot" --persistent_worker </dev/null 2>&1 | tail -60 || echo "no gdb"
}
dbg() { # where the runner crashes when a worker test starts it
  local rc d sdk f e; cd "$HEAD/rules_dart/e2e/build_runner"; echo "$BB" >.bazelrc.user
  (sudo apt-get update -qq && sudo apt-get install -y -qq gdb) >/dev/null 2>&1 || say "no gdb"; sudo sysctl -w "kernel.core_pattern=$SCR/core.%e.%p" >/dev/null; ulimit -c unlimited
  last 2 bazel build @pub_deps//build_runner:runner @pub_deps//build_runner:sdk_summary; d="$(bazel info output_base)"; sdk="$d/external/$(ls "$d/external" | grep -E '\+dart_linux-x64$' | head -1)"
  f="$PWD/$(find -L bazel-out/k8-fastbuild/bin -name 'runner.aot' | head -1)"; say "$(file -L "$f" | cut -c1-200)"; e="$SCR/emb"; mkdir -p "$e"; echo 'class Ui {}' >"$e/ui.dart"; printf 'embedded_libs:\n  "dart:ui": "ui.dart"\n' >"$e/_embedder.yaml"
  for a in "--emit-sdk-summary $SCR/s1.sum" "--emit-sdk-summary $SCR/s2.sum --embedder ui --embedder-yaml $e/_embedder.yaml"; do rc=0; (cd "$SCR" && "$f" $a) >"$SCR/o" 2>&1 || rc=$?; say "runner $a: exit $rc $(tail -3 "$SCR/o" | tr '\n' ' ' | cut -c1-300)"; done
  rc=0; bazel test -c fastbuild --strategy=TestRunner=local --test_output=all //worker:undeclared_dep_test >"$SCR/t.log" 2>&1 || rc=$?; say "test, local: exit $rc"; grep -vE "^(INFO|Loading|Analyzing|\[)" "$SCR/t.log" | grep -v "Broken pipe" | head -60
  ls -la "$SCR"/core.* 2>/dev/null | head; for c in "$SCR"/core.*; do [ -f "$c" ] || continue; command -v gdb >/dev/null && gdb -batch -ex bt -ex 'x/8i $pc-16' -ex 'info registers rip rsp' -ex 'info sharedlibrary' "$f" "$c" 2>&1 | tail -50; break; done
  rc=0; (bazel run -c fastbuild //worker:undeclared_dep_test) >"$SCR/r.log" 2>&1 || rc=$?; say "bazel run of the test: exit $rc"; grep -E "Expected|Actual|Bad state|ok|FAIL|tests passed|Some tests" "$SCR/r.log" | head -10
}
tests_() { cd "$HEAD/rules_dart/e2e/build_runner"; echo "$BB" >.bazelrc.user; for m in fastbuild opt; do say "worker tests, -c $m: $( (bazel test -c $m --keep_going //worker:all 2>&1 || true) | grep -E '^//|^Executed' | tr -s ' ' | tr '\n' ';')"; done; }
SMOKE_LIMIT=300 smoke mk
e2e() { local rc=0; cd "$HEAD/rules_dart/e2e/build_runner"; echo "$BB" >.bazelrc.user; bazel test --keep_going //... >"$SCR/e.log" 2>&1 || rc=$?; grep -E "^//|^Executed" "$SCR/e.log" | grep -v " PASSED " | head -20; say "e2e/build_runner, all tests: exit $rc, $(grep -c ' PASSED ' "$SCR/e.log") passed"; return $rc; }
section e2e e2e
finish
