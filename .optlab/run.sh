#!/usr/bin/env bash
# flutter_drive_test takes the .app directory, as #820 does for flutter_integration_test (iOS): a workspace with both kinds
# of test builds the app's shared parts in one configuration. e2e/integration_ios plus a drive test of an app with the
# same plugins. A = main + #820, B = A + this change. One output base; the rules are switched by the override path.
set -euo pipefail
export SECTION_LIMIT=1500
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" W="$RUNNER_TEMP/w" WS="$RUNNER_TEMP/w/ws" A="$RUNNER_TEMP/a"
mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
B() { (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob" "$@" --color=no --curses=no --incompatible_exclude_starlark_flags_from_exec_config --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 '--host_per_file_copt=.*/(abseil-cpp|rules_swift|protobuf|nlohmann_json|upb|zlib)[^/]*/.*[.](cc|cpp|c)$@-O0,-g0'); }
quiet() { local f="$OUT/$1.log"; shift; "$@" > "$f" 2>&1 || { grep -nE 'ERROR|error:|FAIL' "$f" | sed -n 1,20p; tail -100 "$f"; return 1; }; }
use_rules() { # ROOT: the workspace's two overrides point at ROOT's modules
  python3 - "$WS/MODULE.bazel" "$1" <<'P'
import sys
p, root = sys.argv[1:]; t = open(p + ".orig").read()
a, b = 'path = "../.."', 'path = "../../../rules_dart"'
assert t.count(a) == 1 and t.count(b) == 1
open(p, "w").write(t.replace(b, 'path = "%s/rules_dart"' % root).replace(a, 'path = "%s/rules_flutter"' % root))
P
  echo "rules from $1 ($(git -C "$1" log --oneline -1 | cut -c1-80))"
}
setup() {
  git -C "$HEAD" worktree add --detach "$A" "$(git -C "$HEAD" log --format=%H -1 --grep="#820's change")"
  git -C "$HEAD" diff --stat "$(git -C "$A" rev-parse HEAD)" HEAD -- rules_flutter rules_dart
  cp -R "$HEAD/rules_flutter/e2e/integration_ios" "$WS"; cp "$WS/MODULE.bazel" "$WS/MODULE.bazel.orig"
  cp "$L/pass_driver.dart" "$WS/optlab_pass_driver.dart"
  python3 - "$WS/BUILD.bazel" <<'P'
import sys
p = sys.argv[1]; t = open(p).read()
t = 'load("@rules_flutter//flutter:ios.bzl", optlab_drive_test = "flutter_drive_test", optlab_ios_app = "flutter_ios_app", optlab_sim_app = "ios_sim_debug_app")\n' + t
t += '''
flutter_application(
    name = "optlab_drive_flutter",
    package_name = "integration_ios",
    srcs = ["lib/main.dart"],
    defines = ["COV79_GREETING=hello, world=ok"],
    features = ["-dart_layering_check"],
    main = "lib/main.dart",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = ["assets/logo.png", "shaders/ink_stub.frag"],
    deps = ["//android_only_plugin", "//dart_registration_plugin", "//ffi_plugin", "//ios_greeting_plugin", "//xcframework_plugin", "@deps//:flutter", "@deps//:flutter_localizations", "@deps//:intl"],
)

optlab_ios_app(name = "optlab_drive_ios", application = ":optlab_drive_flutter", bundle_id = "com.rulesflutter.optlabdrive", tags = ["manual"])

optlab_sim_app(name = "optlab_drive_sim", app = ":optlab_drive_ios", tags = ["manual"])

optlab_drive_test(name = "optlab_drive_test", app = ":optlab_drive_sim", driver = "optlab_pass_driver.dart")
'''
open(p, "w").write(t)
P
  use_rules "$HEAD"
}
timed() { # LABEL ARGS...: one build with a profile, its time, its actions and the output directories
  local label="$1" t0; shift; t0=$(now)
  quiet "$label" B build "$@" --profile="$OUT/$label.json.gz" --verbose_failures
  say "$label: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label.json.gz" "$label" 25
  (cd "$WS"; ls -d bazel-out/*/ | tr '\n' ' '; echo)
}
first() { timed first-integration //:app_test; }
b_drive() { use_rules "$HEAD"; timed B-drive-after-integration //:optlab_drive_test; }
a_drive() { use_rules "$A"; timed A-drive-after-integration //:optlab_drive_test; }
b_again() { use_rules "$HEAD"; timed B-drive-again //:optlab_drive_test; }
run_b() {
  use_rules "$HEAD"; local t0; t0=$(now)
  quiet run-B B test //:optlab_drive_test --test_output=all --nocache_test_results
  say "B drive test on the simulator: $(since $t0) s"; grep -E 'DRIVE_PASS|install|PASSED|FAILED|simctl' "$OUT/run-B.log" | cut -c1-300 | head -20
  ls -la "$WS"/bazel-bin/ | head -5; (cd "$WS"; find -L bazel-bin/optlab_drive_test.runfiles -maxdepth 3 -name '*.app' -o -maxdepth 3 -name '*.ipa' | head)
}
unit() { cd "$HEAD/rules_flutter"; last 25 bazel --output_base="$RUNNER_TEMP/ob2" test --color=no --curses=no //flutter/tests:flutter_drive_test_test //flutter/tests:ios_integration_test_test //flutter/private/tools:flutter_drive_runner_test //flutter/private/tools:flutter_integration_test_ios_test; }
# second run: the unit and analysis tests only (the first, 49455992678, measured; its unit section failed only on the format of the new test)
unit_all() { cd "$HEAD/rules_flutter"; last 40 bazel --output_base="$RUNNER_TEMP/ob2" test --keep_going --color=no --curses=no --test_output=errors //flutter/tests:flutter_drive_test_test //flutter/tests:ios_integration_test_test //flutter/private/tools:all; }
section unit unit_all
finish
