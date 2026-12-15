#!/usr/bin/env bash
# macOS: a dart_binary exe through `dart compile exe` (A, main) or gen_snapshot plus the Mach-O note writer and codesign in the
# compile wrapper (B). Timing of an edit, behaviour in three modes, the signature, determinism, the writer against dartdev's bytes.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
MODE=$(cat "$HEAD/.optlab/mode")
P="$HEAD/.optlab/prof.py"; M="$HEAD/.optlab/macho.py"
W="$SCR/q"; mkdir -p "$W"; RCQ="$W/rc"
now() { python3 -c 'import time; print(f"{time.time():.3f}")'; }

ws() { # DIR CHECKOUT: rules_dart's quick start on CHECKOUT's rules_dart, tools from source, plus a larger program
  local d="$1" R="$2"; mkdir -p "$d/lib" "$d/bin" "$d/test"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "quick_dart")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "$R/rules_dart")
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.2")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
use_repo(pub, "pub_deps")
EOM
  cp "$BASE/rules_dart/e2e/dart_test_pkg/pubspec.lock" "$d/pubspec.lock"
  printf 'name: greeter\nenvironment:\n  sdk: ^3.11.0\ndependencies:\n  analyzer: any\ndev_dependencies:\n  test: any\n' >"$d/pubspec.yaml"
  cat >"$d/BUILD.bazel" <<'EOB'
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")
exports_files(["pubspec.lock"])
dart_library(name = "greeter", package_name = "greeter", srcs = glob(["lib/**/*.dart"]))
dart_binary(name = "app", main = "bin/main.dart", deps = [":greeter"])
dart_binary(name = "big", main = "bin/big.dart", deps = [":greeter"])
dart_binary(name = "ana", main = "bin/ana.dart", deps = [":greeter", "@pub_deps//:analyzer"])
dart_test(name = "greeter_test", size = "small", main = "test/greeter_test.dart", deps = [":greeter", "@pub_deps//:test"])
EOB
  echo "String greet(String name) => 'Hello, \$name!';" >"$d/lib/greeter.dart"
  printf "import 'package:greeter/greeter.dart';\nvoid main() => print(greet('world'));\n" >"$d/bin/main.dart"
  printf "import 'package:greeter/greeter.dart';\nimport 'package:test/test.dart';\nvoid main() { test('greets', () => expect(greet('x'), startsWith('H'))); }\n" >"$d/test/greeter_test.dart"
  cat >"$d/bin/big.dart" <<'EOD'
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:greeter/greeter.dart';
Future<void> main(List<String> args) async {
  final n = await Isolate.run(() => List.generate(200000, (i) => i * i % 7).fold<int>(0, (a, b) => a + b));
  final m = RegExp(r'(\w+), (\w+)!').firstMatch(greet('isolates'))!;
  var asserts = false;
  assert(asserts = true);
  try { throw StateError('x'); } catch (e, st) { print('caught $e, ${st.toString().isNotEmpty}'); }
  final dir = Directory.systemTemp.createTempSync('big'); File('${dir.path}/f').writeAsStringSync('io'); dir.deleteSync(recursive: true);
  print(jsonEncode({'sum': n, 'groups': [m[1], m[2]], 'asserts': asserts, 'args': args, 'os': Platform.operatingSystem}));
}
EOD
  cat >"$d/bin/ana.dart" <<'EOD'
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:greeter/greeter.dart';
void main(List<String> args) {
  final unit = parseString(content: "String greet(String n) => 'x';\nclass A { int f(int x) => x * 2; }\n").unit;
  print('${greet('analyzer')} ${unit.declarations.length} ${unit.declarations.whereType<ClassDeclaration>().length} ${args.join(',')}');
}
EOD
  echo 9.3.0 >"$d/.bazelversion"
  printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress\ncommon --repo_env=RULES_DART_TOOLS=source\n' "$d.ob" "$RCQ" >"$d/.bazelrc"
}

smoke_() {
  python3 -m py_compile "$P" "$M" "$AB"; bash -n "$HEAD/.optlab/run.sh"
  say "$(sw_vers | tr '\n' ' '); $(uname -m); $(sysctl -n hw.ncpu) CPUs; $(sysctl -n hw.memsize | awk '{printf "%.1f GB", $1/1e9}'); mode $MODE; codesign $(command -v codesign)"
}

fill() {
  ws "$W/xa" "$BASE"; ws "$W/xb" "$HEAD"
  local v t0
  for v in b a; do t0=$(now)
    (cd "$W/x$v" && last 8 bazel build //:app //:big //:ana --profile="$OUT/fill-$v.gz") || { bad "fill $v"; continue; }
    say "fill $v: $(python3 -c "print(f'{$(now) - $t0:.1f}')") s"
    python3 - "$OUT/fill-$v.gz" <<'PY'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]; c = collections.defaultdict(list)
for e in ev:
    if e.get("ph") == "X" and e.get("cat") == "action processing" and e["name"].startswith("Compiling Dart"):
        c[" ".join(e["name"].split()[:4])].append(e["dur"] / 1e6)
for k, x in sorted(c.items()): print(f"   {k}: {len(x)} actions, {sum(x):.2f} s, max {max(x):.2f} s")
PY
  done
  apart "$W/xa" "$W/xb"
  cat >"$W/xedit.sh" <<'E'
f="$1/lib/greeter.dart"; if grep -q Hello "$f"; then echo "String greet(String name) => 'Hi, \$name!';" >"$f"; else echo "String greet(String name) => 'Hello, \$name!';" >"$f"; fi
E
}

timing() {
  ab --name "macOS: body edit, then an exe dart_binary over package:analyzer (fastbuild); A dart compile exe (main), B gen_snapshot + Mach-O note + codesign in the wrapper" --pairs 10 --warmup 1 \
    --prep-a "bash $W/xedit.sh $W/xa" --prep-b "bash $W/xedit.sh $W/xb" --a "cd $W/xa && bazel build //:ana" --b "cd $W/xb && bazel build //:ana"
  local v
  for v in a b; do bash "$W/xedit.sh" "$W/x$v"
    (cd "$W/x$v" && bazel build //:ana --execution_log_json_file="$OUT/exec-ana-$v.json" >/dev/null 2>&1) || bad "exec log $v"
    python3 - "$OUT/exec-ana-$v.json" <<'PY2' || true
import json, sys
s = open(sys.argv[1]).read(); d = json.JSONDecoder(); i = 0
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    o, i = d.raw_decode(s, i)
    if o.get("mnemonic") == "DartCompile": print(f"   DartCompile {o.get('targetLabel')}: wall {o.get('metrics', {}).get('executionWallTime')}")
PY2
  done
  ls -l "$W/xa/bazel-bin/ana" "$W/xb/bazel-bin/ana"
}

behaviour() { # both programs in three compilation modes, started directly; the signature; the tests
  local v d m p
  for v in a b; do d="$W/x$v"; mkdir -p "$SCR/xr-$v" "$SCR/sig-$v"
    for m in fastbuild opt dbg; do
      (cd "$d" && last 3 bazel build -c $m //:app //:big //:ana) || { bad "build $v $m"; continue; }
      (cd "$d" && for p in app big ana; do echo "== $p $m"; ./bazel-bin/$p one two; echo "exit $?"; done) >"$SCR/xr-$v/$m.txt" 2>&1 || bad "run $v $m"
      (cd "$d" && ls -lL bazel-bin/app bazel-bin/big; file -L bazel-bin/big) | tee -a "$OUT/sizes.txt"
      cp -L "$d/bazel-bin/big" "$SCR/big-$v-$m"; chmod u+w "$SCR/big-$v-$m"
      # what the signature says, without the hashes that depend on the bytes
      case "$(file -L "$d/bazel-bin/big")" in *Mach-O*) ;; *) continue ;; esac
      codesign -dvvv "$d/bazel-bin/big" 2>&1 | grep -vE '^(Executable|CDHash|CandidateCDHash|CandidateCDHashFull|Hash choices|CMSDigest|Page size|Signature size)' |
        sed -E 's/size=[0-9]+/size=N/; s/hashes=[0-9]+/hashes=N/' >"$SCR/sig-$v/$m.txt" || true
      codesign --verify --strict -v "$d/bazel-bin/big" 2>&1 | sed "s#$d/##" >>"$SCR/sig-$v/$m.txt" || bad "codesign --verify $v $m"
    done
    cat "$SCR/xr-$v/fastbuild.txt"; echo "-- signature $v (opt):"; cat "$SCR/sig-$v/opt.txt"
    (cd "$d" && last 4 bazel test //... --test_output=errors) && say "tests $v: green" || bad "tests $v"
  done
  same "$SCR/xr-a" "$SCR/xr-b" "what app and big print in fastbuild, opt and dbg (started directly)"
  same "$SCR/sig-a" "$SCR/sig-b" "codesign -dvvv (without hashes and sizes) and codesign --verify --strict"
  for m in fastbuild opt; do python3 "$M" show "$SCR/big-a-$m"; python3 "$M" show "$SCR/big-b-$m"
    python3 "$M" rest "$SCR/big-a-$m" "$SCR/big-b-$m" && say "$m: A's and B's exe have the same load commands and runtime bytes; only the snapshot and __LINKEDIT differ" || bad "$m: A's and B's exe differ outside the snapshot"
  done
}

determinism() { # the same action twice: does the exe come out the same? Where do two of main's differ?
  local v d s1 s2
  for v in a b; do d="$W/x$v"
    (cd "$d" && bazel build -c opt //:big >/dev/null 2>&1); cp "$d/bazel-bin/big" "$SCR/det-$v-1"; s1=$(shasum -a 256 "$d/bazel-bin/big" | cut -c1-16)
    chmod u+w "$d/bazel-bin/big" 2>/dev/null || true; rm -f "$d/bazel-bin/big"; (cd "$d" && bazel build -c opt //:big >/dev/null 2>&1); cp "$d/bazel-bin/big" "$SCR/det-$v-2"; s2=$(shasum -a 256 "$d/bazel-bin/big" | cut -c1-16)
    say "determinism $v: $s1 / $s2 $([ "$s1" = "$s2" ] && echo same || echo DIFFERENT): $(cmp -l "$SCR/det-$v-1" "$SCR/det-$v-2" 2>/dev/null | wc -l | tr -d ' ') bytes differ"
    if [ "$s1" != "$s2" ]; then python3 "$M" extract "$SCR/det-$v-1" "$SCR/det-$v-1.snap"; python3 "$M" extract "$SCR/det-$v-2" "$SCR/det-$v-2.snap"
      say "  in the snapshot: $(cmp -l "$SCR/det-$v-1.snap" "$SCR/det-$v-2.snap" | wc -l | tr -d ' ') bytes; strings only in the first: $(strings -a "$SCR/det-$v-1.snap" | grep -v -x -F -f <(strings -a "$SCR/det-$v-2.snap") | head -3 | tr '\n' ' ')"; fi
  done
}

unit() { # the wrapper's own tests in rules_dart, both checkouts
  local v R t="//dart/private/tools:app_jit_aot_args_test //dart/private/tools:app_jit_snapshot_test"
  for v in b a; do [ $v = a ] && R="$BASE" || R="$HEAD"
    (cd "$R/rules_dart" && last 12 bazel test --lockfile_mode=off --output_groups=-dart_analyze,-dart_format --test_output=errors $t) && say "unit tests $v: green" || bad "unit tests $v"
    (cd "$R/rules_dart" && bazel shutdown) || true
  done
}

writer() { # B's writer on A's snapshot note and the SDK's runtime must give dart compile exe's file byte for byte
  local sdk="" r m
  for r in "$W/xb.ob/external/"*; do [ -f "$r/bin/dart" ] && [ -f "$r/bin/dartaotruntime" ] && sdk="$r"; [ -f "$r/dart-sdk/bin/dartaotruntime" ] && sdk="$r/dart-sdk"; done
  say "SDK: $sdk"; [ -n "$sdk" ] || { bad "no Dart SDK found under external/"; ls "$W/xb.ob/external" | head -50 || true; return 0; }
  python3 "$M" show "$sdk/bin/dartaotruntime"
  mkdir -p "$SCR/mo"
  printf "import 'dart:io';\nimport '%s' as s;\nvoid main(List<String> a) => exit(s.writeAppAotMachOExe(dartaotruntime: File(a[0]), snapshot: File(a[1]), output: File(a[2])));\n" \
    "file://$HEAD/rules_dart/dart/private/tools/app_jit_snapshot.dart" >"$SCR/mo/check.dart"
  for m in fastbuild opt; do
    python3 "$M" extract "$SCR/big-a-$m" "$SCR/mo/snap-$m" || { bad "no snapshot note in A's $m exe"; continue; }
    mkdir -p "$SCR/mo/$m"
    "$sdk/bin/dart" "$SCR/mo/check.dart" "$sdk/bin/dartaotruntime" "$SCR/mo/snap-$m" "$SCR/mo/$m/big" || { bad "the writer failed ($m)"; continue; }
    if cmp "$SCR/big-a-$m" "$SCR/mo/$m/big"; then say "Mach-O writer, $m: B's writer + codesign on dart compile exe's snapshot = dart compile exe's file, byte for byte ($(wc -c <"$SCR/mo/$m/big" | tr -d ' ') B)"
    else bad "Mach-O writer $m: bytes differ"; python3 "$M" show "$SCR/big-a-$m"; python3 "$M" show "$SCR/mo/$m/big"; cmp -l "$SCR/big-a-$m" "$SCR/mo/$m/big" | head -20 || true; fi
    "$SCR/mo/$m/big" x && say "the rewritten $m exe runs" || bad "the rewritten $m exe does not run"
  done
  # the formatter on the changed file (SDK of the run)
  local f=rules_dart/dart/private/tools/app_jit_snapshot.dart
  "$sdk/bin/dart" format --output=none --set-exit-if-changed --language-version=3.14 "$BASE/$f" || bad "the formatter settings change main's copy"
  "$sdk/bin/dart" format --output=none --set-exit-if-changed --language-version=3.14 "$HEAD/$f" && say "app_jit_snapshot.dart is formatted" ||
    { "$sdk/bin/dart" format --language-version=3.14 "$HEAD/$f" >/dev/null; git -C "$HEAD" diff -- rules_dart >"$OUT/format.patch"; head -80 "$OUT/format.patch"; }
  for v in a b; do (cd "$W/x$v" && bazel shutdown) || true; done
}

SMOKE_LIMIT=120 smoke smoke_; export SECTION_LIMIT=900
case "$MODE" in
  macos-exe) section fill fill; section timing timing fill; section behaviour behaviour fill; section determinism determinism fill; section writer writer behaviour; section unit unit ;;
esac
finish
