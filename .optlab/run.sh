#!/usr/bin/env bash
# The link_modules check (DartLinkCheck) and the gen-kernel wrapper's per-source path work at the scale of a real closure: the Dart
# quick start (released rules_dart v0.45.0) plus an exe over package:analyzer (about 2,500 sources with its dependencies).
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
MODE=$(cat "$HEAD/.optlab/mode")
P="$HEAD/.optlab/prof.py"; DV=0.45.0; FV=0.51.0; REL=https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download
W="$SCR/q"; mkdir -p "$W"; RCQ="$W/rc"

integrity() { curl -fsSL -o "$W/a.tgz" "$1"; echo "sha256-$(openssl dgst -sha256 -binary "$W/a.tgz" | base64 | tr -d '\n')"; }
qd() { # DIR: the Dart quick start: rules_dart's README, a library, a binary, a test with package:test
  local d="$1"; mkdir -p "$d/lib" "$d/bin" "$d/test"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "quick_dart")
bazel_dep(name = "ai_rules_dart", version = "$DV", repo_name = "rules_dart")
archive_override(
    module_name = "ai_rules_dart",
    urls = ["$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"],
    integrity = "$IDART",
    strip_prefix = "rules_dart-$DV",
)
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.2")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
use_repo(pub, "pub_deps")
EOM
  cp "$BASE/rules_dart/e2e/dart_test_pkg/pubspec.lock" "$d/pubspec.lock"
  printf 'name: greeter\nenvironment:\n  sdk: ^3.11.0\ndev_dependencies:\n  test: any\n' >"$d/pubspec.yaml"
  cat >"$d/BUILD.bazel" <<'EOB'
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")
exports_files(["pubspec.lock"])
dart_library(name = "greeter", package_name = "greeter", srcs = glob(["lib/**/*.dart"]))
dart_binary(name = "app", main = "bin/main.dart", deps = [":greeter"])
dart_test(name = "greeter_test", size = "small", main = "test/greeter_test.dart", deps = [":greeter", "@pub_deps//:test"])
EOB
  echo "String greet(String name) => 'Hello, \$name!';" >"$d/lib/greeter.dart"
  printf "import 'package:greeter/greeter.dart';\nvoid main() => print(greet('world'));\n" >"$d/bin/main.dart"
  printf "import 'package:greeter/greeter.dart';\nimport 'package:test/test.dart';\nvoid main() { test('greets', () => expect(greet('x'), startsWith('H'))); }\n" >"$d/test/greeter_test.dart"
  ws_rc "$d"
}
qf() { # DIR: rules_flutter's README: flutter create's counter app and its widget test
  local d="$1"; mkdir -p "$d/test"; cp -r "$BASE/rules_flutter/e2e/android_modules/lib" "$d/"
  cp "$BASE/rules_flutter/e2e/android_modules/pubspec.yaml" "$BASE/rules_flutter/e2e/android_modules/pubspec.lock" "$d/"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "counter")
bazel_dep(name = "ai_rules_flutter", version = "$FV", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "$DV", repo_name = "rules_dart")
archive_override(
    module_name = "ai_rules_flutter",
    urls = ["$REL/rules_flutter-v$FV/rules_flutter-v$FV.tar.gz"],
    integrity = "$IFLUTTER",
    strip_prefix = "rules_flutter-$FV",
)
archive_override(
    module_name = "ai_rules_dart",
    urls = ["$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"],
    integrity = "$IDART",
    strip_prefix = "rules_dart-$DV",
)
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.7")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
EOM
  cat >"$d/BUILD.bazel" <<EOB
load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")
exports_files(["pubspec.lock"])
flutter_library(name = "lib", package_name = "counter", srcs = glob(["lib/**/*.dart"]), deps = ["@deps//:flutter"])
flutter_application(name = "my_app", package_name = "counter", main = "lib/main.dart", deps = [":lib"])
flutter_test(name = "widget_test", package_name = "counter", main = "test/widget_test.dart", deps = [":lib", "@deps//:flutter", "@deps//:flutter_test"])
EOB
  cat >"$d/test/widget_test.dart" <<'EOT'
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:counter/main.dart';

void main() {
  testWidgets('Counter increments smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('0'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
  });
}
EOT
  ws_rc "$d"
  printf 'common --tool_java_language_version=25\ncommon --tool_java_runtime_version=remotejdk_25\n' >>"$d/.bazelrc"
}
ws_rc() { printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$1.ob" "$RCQ" >"$1/.bazelrc"; echo 9.3.0 >"$1/.bazelversion"; }
variant() { # SRC DST LINE...: DST is a copy of SRC's sources with LINEs added to its .bazelrc (startup lines first)
  local s="$1" d="$2"; shift 2; rm -rf "$d"; mkdir -p "$d"
  (cd "$s" && tar cf - --exclude='bazel-*' .) | (cd "$d" && tar xf -)
  { for l in "$@"; do case "$l" in startup*) echo "$l" ;; esac; done
    sed "s#$s.ob#$d.ob#" "$s/.bazelrc"
    for l in "$@"; do case "$l" in startup*) ;; *) echo "$l" ;; esac; done; } >"$d/.bazelrc.new"
  mv "$d/.bazelrc.new" "$d/.bazelrc"; echo "== $d/.bazelrc"; cat "$d/.bazelrc"
}
# edits that flip between two states, so every timed run has a real change
cat >"$W/fedit.sh" <<'E'
f="$1/lib/main.dart"; if grep -q 'You have pushed the button this many times:' "$f"; then sed -i 's/You have pushed the button this many times:/Pushed:/' "$f"; else sed -i 's/Pushed:/You have pushed the button this many times:/' "$f"; fi
E
cat >"$W/dedit.sh" <<'E'
f="$1/lib/greeter.dart"; if grep -q Hello "$f"; then echo "String greet(String name) => 'Hi, \$name!';" >"$f"; else echo "String greet(String name) => 'Hello, \$name!';" >"$f"; fi
E
down() { local d; for d in "$@"; do (cd "$d" && bazel shutdown) >/dev/null 2>&1 || true; done; }


qa() { # DIR: the Dart quick start plus //:ana, an exe over package:analyzer
  qd "$1"
  printf 'name: greeter\nenvironment:\n  sdk: ^3.11.0\ndependencies:\n  analyzer: any\ndev_dependencies:\n  test: any\n' >"$1/pubspec.yaml"
  printf 'dart_binary(name = "ana", main = "bin/ana.dart", deps = [":greeter", "@pub_deps//:analyzer"])\n' >>"$1/BUILD.bazel"
  cat >"$1/bin/ana.dart" <<'EOD'
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:greeter/greeter.dart';
void main(List<String> args) {
  final unit = parseString(content: "class A { int f(int x) => x * 2; }\n").unit;
  print('${greet('analyzer')} ${unit.declarations.length}');
}
EOD
}
smoke_() {
  python3 -m py_compile "$P" "$AB"; bash -n "$HEAD/.optlab/run.sh"
  say "$(uname -a | cut -c1-100); $(nproc) CPUs; mode $MODE"
  IDART=$(integrity "$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"); echo "IDART=$IDART" >"$W/ids"; IFLUTTER=x; echo "IFLUTTER=x" >>"$W/ids"
}
fill() {
  . "$W/ids"; qa "$W/d"
  (cd "$W/d" && last 4 bazel build //:ana --profile="$OUT/fill.gz") || { bad "fill"; return 1; }
  python3 "$P" "$OUT/fill.gz" 12 | head -40
  "$W/d/bazel-bin/ana" || bad "ana does not run"
}
linkcheck() {
  local i
  for i in 1 2 3; do bash "$W/dedit.sh" "$W/d"
    (cd "$W/d" && bazel build //:ana --profile="$OUT/edit-$i.gz" --execution_log_json_file="$OUT/exec-$i.json" >"$OUT/edit-$i.log" 2>&1) || bad "edit $i"
    python3 "$P" "$OUT/edit-$i.gz" 8 | sed -n '/actions,/,/categories/p' | head -20 || true
  done
  python3 - "$OUT/exec-3.json" <<'PY2' || true
import json, sys
s = open(sys.argv[1]).read(); d = json.JSONDecoder(); i = 0
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    o, i = d.raw_decode(s, i)
    m = o.get("metrics", {})
    print(f"   {o.get('mnemonic')}: wall {m.get('executionWallTime')}, setup {m.get('setupTime')}, inputs {len(o.get('inputs', []))}, runner {o.get('runner')}")
PY2
  # the check's command by hand: how many sources, how long
  (cd "$W/d" && bazel aquery "mnemonic('DartLinkCheck', //:ana)" --include_param_files --output=jsonproto >"$OUT/lc-aquery.json" 2>/dev/null) || bad "aquery link check"
  python3 - "$OUT/lc-aquery.json" "$W/d.ob/execroot/_main" "$W/srcs.txt" <<'PY2' || bad "link check by hand"
import json, os, subprocess, sys, time
q = json.load(open(sys.argv[1])); a = q["actions"][0]; ex = sys.argv[2]
pfs = {p["execPath"]: p["arguments"] for p in a.get("paramFiles", [])}
argv = []
for x in a["arguments"]:
    if x.startswith("@") and x[1:] in pfs: argv += pfs[x[1:]]
    elif x.startswith("@") and os.path.exists(os.path.join(ex, x[1:])): argv += open(os.path.join(ex, x[1:])).read().split("\n")
    else: argv.append(x)
print("argv:", " ".join(argv)[:300], "| param files:", list(pfs)[:3])
srcs = [argv[i + 1] for i, x in enumerate(argv) if x == "--src"]
open(sys.argv[3], "w").write("\n".join(srcs) + "\n")
size = sum(os.path.getsize(os.path.join(ex, s)) for s in srcs if os.path.isfile(os.path.join(ex, s)))
print(f"link check over {len(srcs)} sources, {size / 1e6:.1f} MB")
tool = argv[1]; rest = [x for x in argv[2:] if x]
pf = sys.argv[3] + ".params"; open(pf, "w").write("\n".join(rest) + "\n")
for i in range(5):
    t = time.perf_counter(); r = subprocess.run([os.path.join(ex, argv[0]), tool, "@" + pf], cwd=ex, capture_output=True, text=True); w = time.perf_counter() - t
    print(f"by hand {i}: {w:.3f} s, exit {r.returncode} {r.stderr[-200:]}")
PY2
  [ "$MODE" = lcbench ] && return 0
  # the upper bound of any gain in the check: the same edit with validations off
  variant "$W/d" "$W/dv" 'build --norun_validations'
  ab --name "Dart exe over package:analyzer: body edit, then bazel build; A with the link check (default), B --norun_validations" --pairs 10 --warmup 1 \
    --prep-a "bash $W/dedit.sh $W/d" --prep-b "bash $W/dedit.sh $W/dv" --a "cd $W/d && bazel build //:ana" --b "cd $W/dv && bazel build //:ana"
  down "$W/dv"
}
gkwrapper() { # the gen-kernel wrapper over the same closure: -c dbg compiles //:ana from sources through it
  local sdk="" r
  (cd "$W/d" && last 3 bazel build -c dbg //:ana --profile="$OUT/dbg.gz") || { bad "dbg build"; return 0; }
  bash "$W/dedit.sh" "$W/d"; (cd "$W/d" && bazel build -c dbg //:ana --profile="$OUT/dbg-edit.gz" >/dev/null 2>&1) || bad "dbg edit"
  python3 "$P" "$OUT/dbg-edit.gz" 8 | sed -n '/actions,/,/categories/p' | head -16 || true
  (cd "$W/d" && bazel aquery -c dbg "mnemonic('DartKernel', //:ana)" --include_param_files --output=jsonproto >"$OUT/gk-aquery.json" 2>/dev/null) || bad "aquery gen-kernel"
  for r in "$W/d.ob/external/"*; do [ -x "$r/bin/dart" ] && [ -f "$r/bin/dartaotruntime" ] && sdk="$r"; done; say "SDK: $sdk"
  python3 - "$OUT/gk-aquery.json" "$W/d.ob/execroot/_main" "$W/gk" <<'PY2' || bad "gen-kernel inputs"
import json, os, sys
q = json.load(open(sys.argv[1])); ex = sys.argv[2]
for a in q["actions"]:
    argv = a["arguments"]
    if "--gen-kernel" not in argv: continue
    pfs = {p["execPath"]: p["arguments"] for p in a.get("paramFiles", [])}
    roots = [argv[i + 1] for i, x in enumerate(argv) if x == "--filesystem-root"]
    isf = [x.split("=", 1)[1] for x in argv if x.startswith("--input-sources-file=")]
    srcs = (pfs.get(isf[0]) or (open(os.path.join(ex, isf[0])).read().split() if os.path.exists(os.path.join(ex, isf[0])) else [])) if isf else []
    open(sys.argv[3] + ".srcs", "w").write("\n".join(srcs) + "\n"); open(sys.argv[3] + ".roots", "w").write("\n".join(roots) + "\n")
    print(f"gen-kernel action: {len(srcs)} declared sources, roots {roots}, param files {list(pfs)[:3]}")
    break
PY2
  [ -s "$W/gk.srcs" ] || { bad "no gen-kernel action found"; return 0; }
  (cd "$W/d.ob/execroot/_main" && "$sdk/bin/dart" "$HEAD/.optlab/gkbench.dart" "$W/gk.srcs" $(cat "$W/gk.roots")) || bad "gkbench"
}
lcbench() { # link_check's scan as the AOT tool runs it, main against #755's prefilter
  local sdk="" r; for r in "$W/d.ob/external/"*; do [ -x "$r/bin/dart" ] && [ -f "$r/bin/dartaotruntime" ] && sdk="$r"; done; say "SDK: $sdk"
  [ -s "$W/srcs.txt" ] || { bad "no source list"; return 0; }
  sed "s#LINK_CHECK#file://$BASE/rules_dart/dart/private/tools/link_check.dart#" "$HEAD/.optlab/lcbench.dart" >"$W/lcbench.dart"
  "$sdk/bin/dart" compile aot-snapshot -o "$W/lcbench.aot" "$W/lcbench.dart" || { bad "lcbench compile"; return 0; }
  (cd "$W/d.ob/execroot/_main" && "$sdk/bin/dartaotruntime" "$W/lcbench.aot" "$W/srcs.txt") || bad "lcbench"
  (cd "$W/d.ob/execroot/_main" && "$sdk/bin/dartaotruntime" "$W/lcbench.aot" "$W/srcs.txt") || bad "lcbench 2"
}
SMOKE_LIMIT=120 smoke smoke_; export SECTION_LIMIT=900
case "$MODE" in
  linkscale) section fill fill; section linkcheck linkcheck fill; section gkwrapper gkwrapper fill ;;
  lcbench) section fill fill; section linkcheck linkcheck fill; section lcbench lcbench linkcheck ;;
esac
finish
