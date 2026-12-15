#!/usr/bin/env bash
# L5 cov-parity: `bazel coverage` (combined LCOV and per-test coverage.dat) against stock, on the same tests, main's rules ($BASE).
# Flutter: e2e/stock_dev_loop (loop_ws.py) + .optlab/cov/flutter (package counter, lib/cov: ignore-line, ignore-start/end,
# ignore-file, a part file, a committed .g.dart, a genrule-written .g.dart, a file no test loads; 3 tests) against
# `flutter test --coverage` (3.47.7). Dart: e2e/dart_test_pkg's lock + .optlab/cov/dart (the same sources as package covdart)
# against `dart test --coverage` + `format_coverage --lcov --report-on=lib` (with and without --check-ignore) and
# `test_with_coverage`, on the SDK Bazel downloaded. Then genhtml on every report from the workspace root.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=1000 SMOKE_LIMIT=420
export F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" W="$RUNNER_TEMP/ws" DW="$RUNNER_TEMP/dws" ST="$RUNNER_TEMP/stock" DST="$RUNNER_TEMP/dstock"
. "$L/sections.sh"
say() { tee -a "$S"; }
FT="//:cov_a_test //:cov_b_test //:cov_c_test"
DT="//:a_test //:b_test //:c_test"
E2E_FLAGS="--combined_report=lcov --instrumentation_filter=^// --instrument_test_targets=false"
mkdir -p "$O/lcov"

setup() { # in the background from the start; the stock sections wait for $T/setup.rc
  local t=$SECONDS
  sudo apt-get update -qq > /dev/null 2>&1 || true
  sudo apt-get install -y -qq lcov > "$T/apt.log" 2>&1 || { tail -30 "$T/apt.log"; return 1; }
  genhtml --version || true; echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F" || return 1
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  flutter --version 2>&1 | tail -3; flutter precache --linux > /dev/null 2>&1; echo "Flutter: $((SECONDS - t)) s"
}
wait_setup() {
  local i; for i in $(seq 1 600); do [ -e "$T/setup.rc" ] && break; sleep 2; done
  cat "$T/setup.log"; [ "$(cat "$T/setup.rc" 2> /dev/null)" = 0 ] || { echo "setup failed"; return 1; }
}
check() {
  for f in loop_ws cov_ws lcovcmp; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/cov_ws.py" "$W" "$DW" "$BASE"
  (set +e; setup > "$T/setup.log" 2>&1; echo $? > "$T/setup.rc") &
  cd "$W"; last 3 bazel build --nobuild $FT
  cd "$DW"; last 3 bazel build --nobuild $DT
}
collect() { # WS NAME TESTS...: the combined report and each test's coverage.dat to $O/lcov/NAME*
  local ws="$1" name="$2" t; shift 2; cd "$ws"
  cp "$(bazel info output_path)/_coverage/_coverage_report.dat" "$O/lcov/$name.combined.lcov" || echo "no combined report for $name"
  for t; do f=$(find -L bazel-out/ -path "*/testlogs/${t#//:}/coverage.dat" 2> /dev/null | head -1) || true
    if [ -n "$f" ]; then cp "$f" "$O/lcov/$name.${t#//:}.dat"; else echo "no coverage.dat for $t"; fi; done
  ls -la "$O/lcov" | grep "$name" || true
}
bazel_flutter() {
  cd "$W"; local t=$SECONDS rc=0
  bazel coverage --keep_going --test_output=errors $E2E_FLAGS $FT > "$T/fcov1.log" 2>&1 || rc=$?
  echo "bazel coverage (e2e flags) of the 3 Flutter tests: rc $rc, $((SECONDS - t)) s" | say; grep -E "^//:|PASSED|FAILED|NO STATUS|^ERROR" "$T/fcov1.log" | head -20 || true
  [ $rc = 0 ] || tail -80 "$T/fcov1.log"; cp "$T/fcov1.log" "$O/"
  collect "$W" flutter-e2e $FT
  t=$SECONDS; rc=0; bazel coverage --keep_going --test_output=errors --combined_report=lcov $FT > "$T/fcov2.log" 2>&1 || rc=$?
  echo "bazel coverage --combined_report=lcov (default filter) of the 3 Flutter tests: rc $rc, $((SECONDS - t)) s" | say
  [ $rc = 0 ] || tail -60 "$T/fcov2.log"; cp "$T/fcov2.log" "$O/"
  collect "$W" flutter-default $FT
  grep -n "instrumentation_filter\|INFO: Using default value" "$T/fcov2.log" | head -5 || true
}
bazel_dart() {
  cd "$DW"; local t=$SECONDS rc=0
  bazel coverage --keep_going --test_output=errors $E2E_FLAGS $DT > "$T/dcov1.log" 2>&1 || rc=$?
  echo "bazel coverage (e2e flags) of the 3 Dart tests: rc $rc, $((SECONDS - t)) s" | say; grep -E "^//:|PASSED|FAILED|NO STATUS|^ERROR" "$T/dcov1.log" | head -20 || true
  [ $rc = 0 ] || tail -80 "$T/dcov1.log"; cp "$T/dcov1.log" "$O/"
  collect "$DW" dart-e2e $DT
  t=$SECONDS; rc=0; bazel coverage --keep_going --test_output=errors --combined_report=lcov $DT > "$T/dcov2.log" 2>&1 || rc=$?
  echo "bazel coverage --combined_report=lcov (default filter) of the 3 Dart tests: rc $rc, $((SECONDS - t)) s" | say
  [ $rc = 0 ] || tail -60 "$T/dcov2.log"; cp "$T/dcov2.log" "$O/"
  collect "$DW" dart-default $DT
  find -L "$(bazel info output_base)/external" -maxdepth 4 -name dart -path "*/bin/dart" 2> /dev/null > "$T/dart_all" || true; head -5 "$T/dart_all"
  head -1 "$T/dart_all" > "$T/dart_path"; [ -s "$T/dart_path" ] || echo "$F/bin/cache/dart-sdk/bin/dart" > "$T/dart_path"; cat "$T/dart_path"
  "$(cat "$T/dart_path")" --version
}
stock_flutter() {
  wait_setup
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; cp cov_made.txt lib/cov/made.g.dart
  flutter pub get > "$T/pubget.log" 2>&1 || { tail -30 "$T/pubget.log"; return 1; }
  local t=$SECONDS rc=0
  flutter test --coverage test/cov_a_test.dart test/cov_b_test.dart test/cov_c_test.dart > "$T/ftest.log" 2>&1 || rc=$?
  echo "stock flutter test --coverage of the 3 tests: rc $rc, $((SECONDS - t)) s" | say; tail -5 "$T/ftest.log"
  cp coverage/lcov.info "$O/lcov/stock-flutter.lcov"
  rc=0; flutter test --coverage --branch-coverage --coverage-path=coverage/branch.info test/cov_a_test.dart test/cov_b_test.dart test/cov_c_test.dart > "$T/ftest2.log" 2>&1 || rc=$?
  echo "stock flutter test --coverage --branch-coverage: rc $rc" | say; tail -3 "$T/ftest2.log"; cp coverage/branch.info "$O/lcov/stock-flutter-branch.lcov" || true
}
stock_dart() {
  wait_setup
  local dart; dart="$(cat "$T/dart_path")"; "$dart" --version
  rm -rf "$DST"; mkdir -p "$DST"; (cd "$DW" && tar --exclude='./bazel-*' -cf - .) | (cd "$DST" && tar xf -)
  cd "$DST"; cp made.txt lib/src/made.g.dart
  "$dart" pub get > "$T/dpubget.log" 2>&1 || { tail -30 "$T/dpubget.log"; return 1; }; tail -2 "$T/dpubget.log"
  local t=$SECONDS rc=0
  "$dart" test --coverage=cov test/a_test.dart test/b_test.dart test/c_test.dart > "$T/dtest.log" 2>&1 || rc=$?
  echo "stock dart test --coverage=cov of the 3 tests: rc $rc, $((SECONDS - t)) s" | say; tail -3 "$T/dtest.log"
  "$dart" run coverage:format_coverage --lcov --in=cov --out="$O/lcov/stock-dart-fmt.lcov" --report-on=lib
  "$dart" run coverage:format_coverage --lcov --in=cov --out="$O/lcov/stock-dart-fmt-ci.lcov" --report-on=lib --check-ignore
  "$dart" run coverage:format_coverage --help > "$O/format_coverage_help.txt" 2>&1 || true; grep -A2 'check-ignore' "$O/format_coverage_help.txt" || true
  rc=0; "$dart" test --coverage-path="$O/lcov/stock-dart-covpath.lcov" test/a_test.dart test/b_test.dart test/c_test.dart > "$T/dtest2.log" 2>&1 || rc=$?
  echo "stock dart test --coverage-path: rc $rc" | say; tail -3 "$T/dtest2.log"
  rc=0; "$dart" run coverage:test_with_coverage > "$T/twc.log" 2>&1 || rc=$?
  echo "stock dart run coverage:test_with_coverage: rc $rc" | say; tail -3 "$T/twc.log"; cp coverage/lcov.info "$O/lcov/stock-dart-twc.lcov" || true
  "$dart" run coverage:test_with_coverage --help > "$O/twc_help.txt" 2>&1 || true
}
genhtml_all() {
  local f ws rc
  for f in "$O"/lcov/*; do
    case "$f" in */flutter-*|*/stock-flutter*) ws="$W";; *) ws="$DW";; esac
    case "$f" in */stock-flutter*) ws="$ST";; */stock-dart*) ws="$DST";; esac
    rc=0; (cd "$ws" && genhtml -q -o "$T/html/$(basename "$f")" "$f") > "$T/gh.log" 2>&1 || rc=$?
    echo "genhtml $(basename "$f") from $(basename "$ws"): rc $rc" | say; [ $rc = 0 ] || head -8 "$T/gh.log"
  done
}
compare() {
  local o="$O/lcov" c="$O/compare.md"; : > "$c"
  python3 "$L/lcovcmp.py" "Flutter: stock flutter test --coverage vs bazel coverage combined (e2e flags)" "$o/stock-flutter.lcov" "$o/flutter-e2e.combined.lcov" "$ST" >> "$c"
  python3 "$L/lcovcmp.py" "Flutter: stock vs bazel coverage combined (default filter)" "$o/stock-flutter.lcov" "$o/flutter-default.combined.lcov" "$ST" >> "$c"
  python3 "$L/lcovcmp.py" "Flutter: stock (3 tests) vs cov_a_test's coverage.dat (e2e flags)" "$o/stock-flutter.lcov" "$o/flutter-e2e.cov_a_test.dat" "$ST" >> "$c"
  python3 "$L/lcovcmp.py" "Dart: dart test --coverage + format_coverage --report-on=lib vs bazel coverage combined (e2e flags)" "$o/stock-dart-fmt.lcov" "$o/dart-e2e.combined.lcov" "$DST" >> "$c"
  python3 "$L/lcovcmp.py" "Dart: format_coverage --check-ignore vs bazel coverage combined (e2e flags)" "$o/stock-dart-fmt-ci.lcov" "$o/dart-e2e.combined.lcov" "$DST" >> "$c"
  python3 "$L/lcovcmp.py" "Dart: test_with_coverage vs bazel coverage combined (e2e flags)" "$o/stock-dart-twc.lcov" "$o/dart-e2e.combined.lcov" "$DST" >> "$c"
  python3 "$L/lcovcmp.py" "Dart: dart test --coverage-path vs bazel coverage combined (e2e flags)" "$o/stock-dart-covpath.lcov" "$o/dart-e2e.combined.lcov" "$DST" >> "$c"
  python3 "$L/lcovcmp.py" "Flutter: stock --branch-coverage vs bazel coverage combined (e2e flags)" "$o/stock-flutter-branch.lcov" "$o/flutter-e2e.combined.lcov" "$ST" >> "$c"
  python3 "$L/lcovcmp.py" "Dart: format_coverage --check-ignore vs bazel coverage combined (default filter)" "$o/stock-dart-fmt-ci.lcov" "$o/dart-default.combined.lcov" "$DST" >> "$c"
  cat "$c" | say
  for f in "$o"/*; do echo "==== $(basename "$f")"; head -c 6000 "$f"; done
}

smoke check
section fbazel bazel_flutter
section dbazel bazel_dart
section fstock stock_flutter
section dstock stock_dart dbazel
section genhtml genhtml_all
section compare compare
(cd "$W" && bazel shutdown) || true; (cd "$DW" && bazel shutdown) || true
finish
