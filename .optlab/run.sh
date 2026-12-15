#!/usr/bin/env bash
# Windows: what the outline copies (DartOutlineStable, one bash `cp -R` per library) cost in the Dart quick start, and
# whether E21 (an external module writes its published outline itself) and E22 (one multiplex worker publishes them) remove it.
# Arms: main; base = the tree E21 and E22 sit on (#787's first form and E20); e21 = step 1 of #834; e22 = step 1 and step 2
# (b82447b55: the worker copies only workspace modules; external modules keep step 1, no copy). The first run's e22 arm
# (7761bec4b) had step 1 undone.
# Each round deletes the modules and outlines of the target configuration only, so the compiles and copies run again,
# and the tools (built from source here, in the exec configuration) stay.
set -euo pipefail
export GITHUB_WORKSPACE="${GITHUB_WORKSPACE//\\//}" RUNNER_TEMP="${RUNNER_TEMP//\\//}" MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1
export BASE="${BASE//\\//}" HEAD="${HEAD//\\//}" LAB="${HEAD//\\//}/.optlab" OUT="${GITHUB_WORKSPACE//\\//}/optlab-out" SMOKE_LIMIT=1500 SECTION_LIMIT=1200
sed -i '/output_base/d' "$(cygpath -u "$USERPROFILE")/.bazelrc" 2>/dev/null || true
python3() { python "$@"; }; export -f python3
. "$LAB/sections.sh"; export AB_BASH="$(cygpath -w "$(command -v bash)")"
W=C:/q; mkdir -p "$W"; ARMS="main base e21 e22"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
rev() { case $1 in main) echo ead7f08ee;; base) echo 586facfdd;; e21) echo 1a8d5a88c;; e22) echo b82447b55;; esac; }
qd() { # ARM: the Dart quick start of rules_dart's README (a library, a binary, a package:test test) on the arm's rules_dart
  local a=$1 d="$W/$1"; mkdir -p "$d/lib" "$d/bin" "$d/test"
  cat > "$d/MODULE.bazel" <<EOM
module(name = "quick_dart")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "$W/t$a/rules_dart")
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
use_repo(pub, "pub_deps")
EOM
  cp "$W/t$a/rules_dart/e2e/dart_test_pkg/pubspec.lock" "$d/pubspec.lock"
  printf 'name: greeter\nenvironment:\n  sdk: ^3.11.0\ndev_dependencies:\n  test: any\n' > "$d/pubspec.yaml"
  cat > "$d/BUILD.bazel" <<'EOB'
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")
exports_files(["pubspec.lock"])
dart_library(name = "greeter", package_name = "greeter", srcs = glob(["lib/**/*.dart"]))
dart_binary(name = "app", main = "bin/main.dart", deps = [":greeter"])
dart_test(name = "greeter_test", size = "small", main = "test/greeter_test.dart", deps = [":greeter", "@pub_deps//:test"])
EOB
  echo "String greet(String name) => 'Hello, \$name!';" > "$d/lib/greeter.dart"
  printf "import 'package:greeter/greeter.dart';\nvoid main() => print(greet('world'));\n" > "$d/bin/main.dart"
  printf "import 'package:greeter/greeter.dart';\nimport 'package:test/test.dart';\nvoid main() { test('greets', () => expect(greet('x'), 'Hello, x!')); }\n" > "$d/test/greeter_test.dart"
  printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$W/o$a" "$W/rc" > "$d/.bazelrc"; cat "$W/t$a/rules_dart/.bazelversion" > "$d/.bazelversion"; }
wipe() { bash "$LAB/wipe.sh" "$W/$1" -v; }
log() { # ARM NAME: one more wiped round with an execution log: spawns and summed wall time per mnemonic
  wipe $1; (cd "$W/$1" && last 3 bazel test --execution_log_json_file="$(cygpath -m "$W/x$1.json")" //:greeter_test); ls -la "$W/x$1.json"; head -c 600 "$W/x$1.json"; echo
  python "$LAB/spawns.py" "$W/x$1.json" "$1, $2" | tee -a "$GITHUB_STEP_SUMMARY"; cp "$W/x$1.json" "$OUT/exec-$1-$2.json"; }
setup() { local a; for a in $ARMS; do git -C "$HEAD" worktree add -q --detach "$W/t$a" "$(rev $a)"; qd $a; done
  for a in $ARMS; do (cd "$W/$a"; s=$SECONDS; last 4 bazel test //:greeter_test; say "- first test, $a: $((SECONDS - s)) s"; last 2 bazel run //:app); done
  for a in $ARMS; do log $a first; done; }
rounds() { local a c=(); for a in $ARMS; do c+=("$a=bash $LAB/wipe.sh $W/$a;;;cd $W/$a && bazel test //:greeter_test"); done
  python "$LAB/rr.py" "modules and outlines built again, Windows Dart quick start, bazel test //:greeter_test" 7 1 "${c[@]}"
  for a in $ARMS; do log $a again; done; }
smoke setup
section rounds rounds
finish
