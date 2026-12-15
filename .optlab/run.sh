#!/usr/bin/env bash
# Why bundling the Windows desktop app costs ~0.8 s per debug edit (Linux 0.15 s): the counter app of rules_flutter's README
# (released archives), -c dbg, many edits with profiles that record file-system work, the bundle tree, the bundle command by hand.
set -euo pipefail
if [ "${RUNNER_OS:-}" = Windows ]; then
  export GITHUB_WORKSPACE="${GITHUB_WORKSPACE//\\//}" RUNNER_TEMP="${RUNNER_TEMP//\\//}" MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1
  export BASE="${BASE//\\//}" HEAD="${HEAD//\\//}" AB="${AB//\\//}"
  for f in "$HOME/.bazelrc" "$(cygpath -u "$USERPROFILE")/.bazelrc"; do [ -f "$f" ] || touch "$f"; echo "== $f"; cat "$f"; done
  sed -i '/output_base/d' "$(cygpath -u "$USERPROFILE")/.bazelrc"
  python3() { python "$@"; }
fi
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
MODE=$(cat "$HEAD/.optlab/mode")
B="$HEAD/.optlab/bundle.py"
P="$HEAD/.optlab/prof.py"; DV=0.45.0; FV=0.51.0; REL=https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download
if [ "$RUNNER_OS" = Windows ]; then W=C:/q; else W="$SCR/q"; fi # short paths on Windows
mkdir -p "$W"; RCQ="$W/rc"
nat() { if [ "$RUNNER_OS" = Windows ]; then cygpath -m "$1"; else echo "$1"; fi; }

integrity() { # URL: the archive's integrity, as its release notes carry it
  curl -fsSL -o "$W/a.tgz" "$1"; echo "sha256-$(openssl dgst -sha256 -binary "$W/a.tgz" | base64 | tr -d '\n')"; }
qf() { # DIR OS: rules_flutter's README: flutter create's counter app, its widget test, and the desktop app
  local d="$1" os="$2"; mkdir -p "$d/test"; cp -r "$BASE/rules_flutter/e2e/android_modules/lib" "$d/"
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
load("@rules_flutter//flutter:$os.bzl", "flutter_${os}_app")
exports_files(["pubspec.lock"])
flutter_library(name = "lib", package_name = "counter", srcs = glob(["lib/**/*.dart"]), deps = ["@deps//:flutter"])
flutter_application(name = "my_app", package_name = "counter", main = "lib/main.dart", deps = [":lib"])
flutter_test(name = "widget_test", package_name = "counter", main = "test/widget_test.dart", deps = [":lib", "@deps//:flutter", "@deps//:flutter_test"])
flutter_${os}_app(name = "my_app_$os", application = ":my_app")
EOB
  cat >"$d/test/widget_test.dart" <<'EOT'
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:counter/main.dart';

void main() {
  testWidgets('Counter increments smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('0'), findsOneWidget);
    expect(find.text('1'), findsNothing);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('0'), findsNothing);
    expect(find.text('1'), findsOneWidget);
  });
}
EOT
  ws_rc "$d"
  # the README's required settings
  printf 'common --tool_java_language_version=25\ncommon --tool_java_runtime_version=remotejdk_25\nstartup --windows_enable_symlinks\n' >>"$d/.bazelrc"
}
ws_rc() { # the lab's own settings: an output base per workspace, the shared download cache. Nothing else.
  printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$(nat "$1.ob")" "$(nat "$RCQ")" >"$1/.bazelrc"; echo 9.3.0 >"$1/.bazelversion"; }

st() { # WS NAME BAZEL-ARGS...: one phase, timed, with a profile and its summary
  local d="$1" n="$2" t0 rc=0 s; shift 2; t0=$(date +%s%N)
  (cd "$d" && bazel "$@" --profile="$(nat "$OUT/$n.gz")" --noslim_profile --experimental_profile_include_target_label) >"$OUT/$n.log" 2>&1 || rc=$?
  s=$(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')")
  say "| $n | $s s | exit $rc | $(grep -E '^INFO: (Analyzed|Elapsed|[0-9]+ process)' "$OUT/$n.log" | sed 's/INFO: //' | tr '\n' ' ' | cut -c1-200) |"
  [ $rc = 0 ] || { tail -60 "$OUT/$n.log"; bad "$n: exit $rc"; return 0; }
  echo "== $n" >>"$OUT/phases.txt"; python3 "$P" "$OUT/$n.gz" 15 | tee -a "$OUT/phases.txt" | head -70
}
inventory() { # WS NAME: what the first result left on disk
  local d="$1" o="$1.ob"
  say "$2: download cache $(du -sm "$RCQ" | cut -f1) MB in $(find "$RCQ/content_addressable" -name file 2>/dev/null | wc -l) files; external/ $(du -sm "$o/external" | cut -f1) MB in $(ls "$o/external" | grep -vc marker) repositories; output base $(du -sm "$o" | cut -f1) MB"
  (cd "$o/external" && for r in $(ls | grep -v '\.marker$'); do echo "$(du -sm "$r" 2>/dev/null | cut -f1) $r"; done | sort -rn | head -40) | tee "$OUT/$2-repos.txt"
  find "$RCQ/content_addressable" -name file -size +1M -printf '%s %h\n' 2>/dev/null | sort -rn | head -20 | awk '{printf "  %6.1f MB %s\n", $1/1e6, $2}'
}
platform() {
  say "$(uname -a | cut -c1-120); $(nproc 2>/dev/null || echo ?) CPUs; mode $MODE"
  if [ "$RUNNER_OS" = Windows ]; then
    powershell -NoProfile -Command "Get-MpComputerStatus | Select-Object RealTimeProtectionEnabled,AntivirusEnabled,IsTamperProtected | Format-List; (Get-MpPreference).ExclusionPath" 2>&1 | head -20 || true
    say "Developer mode (symlinks without admin): $(reg query 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' 2>/dev/null | grep -i AllowDevelopment || echo unknown); admin: $(net session >/dev/null 2>&1 && echo yes || echo no)"
    which bash python cmd 2>&1 | head; echo "BAZEL_SH=${BAZEL_SH:-}; BAZEL_VC=${BAZEL_VC:-}"
  fi
  local t0; t0=$(date +%s%N); mkdir -p "$W/v"; echo 9.3.0 >"$W/v/.bazelversion"; (cd "$W/v" && bazel --output_base="$(nat "$W/v.ob")" version | head -3; bazel --output_base="$(nat "$W/v.ob")" shutdown)
  say "bazelisk + Bazel 9.3.0 + a first server start: $(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')") s"
  IDART=$(integrity "$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"); IFLUTTER=$(integrity "$REL/rules_flutter-v$FV/rules_flutter-v$FV.tar.gz")
  echo "IDART=$IDART" >"$W/ids"; echo "IFLUTTER=$IFLUTTER" >>"$W/ids"; cat "$W/ids"
}

VFS="" # profile tasks that record file-system work, when this Bazel knows them
vfs_probe() {
  local d="$1" t c
  for c in "VFS_STAT VFS_DIR VFS_MD5 VFS_DELETE VFS_OPEN VFS_READ VFS_WRITE VFS_XATTR VFS_READLINK" "VFS_STAT VFS_DIR VFS_DIGEST VFS_DELETE VFS_OPEN VFS_READ VFS_WRITE" "VFS_STAT VFS_DIR"; do
    VFS=""; for t in $c; do VFS="$VFS --experimental_profile_additional_tasks=$t"; done
    if (cd "$d" && bazel build -c dbg --nobuild //:my_app_windows $VFS --profile="$(nat "$OUT/probe.gz")") >"$OUT/probe.log" 2>&1; then say "profile tasks: $c"; return 0; fi
    tail -5 "$OUT/probe.log"
  done
  VFS=""; say "profile tasks: none of the VFS ones"
}
ed() { local f="$1/lib/main.dart"; if grep -q 'Pushed A:' "$f"; then sed -i 's/Pushed A:/Pushed B:/' "$f"; elif grep -q 'Pushed B:' "$f"; then sed -i 's/Pushed B:/Pushed A:/' "$f"; else sed -i 's/You have pushed the button this many times:/Pushed A:/' "$f"; fi; }
bundle_tree() { # WS NAME: every file of the debug bundle
  local d="$1"
  (cd "$d" && find -L bazel-bin/my_app_windows -type f -printf '%s %p\n' | sort -rn) >"$OUT/$2-tree.txt" 2>/dev/null || true
  say "$2: $(wc -l <"$OUT/$2-tree.txt") files, $(awk '{s+=$1} END {printf "%.1f MB", s/1e6}' "$OUT/$2-tree.txt"); largest:"; head -8 "$OUT/$2-tree.txt"
  (cd "$d" && find -L bazel-bin/my_app_windows -type f | head -3 | while read f; do ls -l "$f"; attrib "$(cygpath -w "$f")" 2>/dev/null; done) || true
}
winbundle() {
  . "$W/ids"; local d="$W/f" i; qf "$d" windows; cat "$d/.bazelrc"
  say "| phase | seconds | result | Bazel says |"; say "|---|---|---|---|"
  st "$d" b0-first-debug-app build -c dbg //:my_app_windows
  bundle_tree "$d" debug
  vfs_probe "$d"
  for i in 1 2 3 4 5 6 7 8; do ed "$d"; st "$d" b1-edit-$i build -c dbg //:my_app_windows $VFS; python3 "$B" "$OUT/b1-edit-$i.gz" | tee -a "$OUT/bundle-parts.txt"; done
  # no edit: only the bundle's output is gone, so only the bundle action runs again
  for i in 1 2 3 4; do (cd "$d" && chmod -R u+w bazel-bin/my_app_windows/my_app_windows && rm -rf bazel-bin/my_app_windows/my_app_windows); st "$d" b2-rebundle-$i build -c dbg //:my_app_windows $VFS; python3 "$B" "$OUT/b2-rebundle-$i.gz" | tee -a "$OUT/bundle-parts.txt"; done
  # the debug bundle's config and command, run by hand into a scratch directory
  (cd "$d" && bazel aquery -c dbg "mnemonic('FlutterWindowsBundle', //:my_app_windows)" --output=jsonproto >"$OUT/aquery.json" 2>"$OUT/aquery.log") || bad "aquery"
  python3 - "$OUT/aquery.json" "$d" "$W/hand" <<'PY2' || bad "bundle by hand"
import json, os, shutil, subprocess, sys, time
q = json.load(open(sys.argv[1])); a = q["actions"][0]; argv = a["arguments"]; ex = sys.argv[2] + ".ob/execroot/_main"
argv[0] = os.path.join(ex, argv[0]) # Windows resolves a relative program against the parent's directory
print("argv:", " ".join(argv)[:400])
cfg = argv[argv.index("--config") + 1]; c = json.load(open(os.path.join(ex, cfg)))
out = sys.argv[3]; c["output_dir"] = out; open(sys.argv[3] + ".json", "w").write(json.dumps(c))
print("copies:", len(c.get("copies", [])), "copy_dirs:", [x["src"] for x in c.get("copy_dirs", [])])
for i in range(5):
    shutil.rmtree(out, ignore_errors=True); t = time.perf_counter()
    r = subprocess.run(argv[:argv.index("--config")] + ["--config", sys.argv[3] + ".json"], cwd=ex, capture_output=True, text=True)
    w = time.perf_counter() - t; print(f"bundle by hand {i}: {w:.3f} s, exit {r.returncode} {r.stderr[-300:]}")
# the hello-world cost of the tool's VM: an empty config
open(sys.argv[3] + "-empty.json", "w").write(json.dumps({"output_dir": out + "-empty", "copies": []}))
for i in range(3):
    t = time.perf_counter(); subprocess.run(argv[:argv.index("--config")] + ["--config", sys.argv[3] + "-empty.json"], cwd=ex, capture_output=True)
    print(f"tool with nothing to copy {i}: {time.perf_counter() - t:.3f} s")
import hashlib
t = time.perf_counter(); n = 0; size = 0
for root, _, files in os.walk(out):
    for f in files:
        h = hashlib.sha256(); p = os.path.join(root, f)
        with open(p, "rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 20), b""): h.update(chunk); size += len(chunk)
        n += 1
print(f"sha256 of the bundle by python: {n} files, {size / 1e6:.1f} MB, {time.perf_counter() - t:.3f} s")
PY2
  (cd "$d" && bazel shutdown)
}
smoke_() { python3 -m py_compile "$P" "$B"; bash -n "$HEAD/.optlab/run.sh"; platform; }
SMOKE_LIMIT=300 smoke smoke_
case "$MODE" in
  windows-bundle) section winbundle winbundle ;;
esac
finish
