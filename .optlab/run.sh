#!/usr/bin/env bash
# L17: Dart packages of other platforms in an iOS app. The 20-plugin app of part A (.optlab/p20gen, swiftpm_model):
# 1) rules sim debug clean build: every DartKernel package module (execution log) against the packages the linked
#    kernel_blob.bin names; 2) stock `flutter build bundle --debug --target-platform=ios` of the same app: the packages its
#    frontend reads (.d files) and names in its kernel_blob.bin; 3) rules device release: packages the AOT App names.
set -uo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" WS="$RUNNER_TEMP/w/ws" S="$RUNNER_TEMP/w/stock" G="$HEAD/.optlab/p20gen"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true
mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
FLAGS=(--repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no)
B() { (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob2" "$@"); }
DBG=(-c dbg --ios_multi_cpus=sim_arm64 //:app)
REL=(-c opt --ios_multi_cpus=arm64 //:app_device)
OP() { python3 "$L/otherplat.py" "$@"; }
build() { # LABEL ARGS...
  local label="$1" t0; shift; t0=$(now)
  B build "${FLAGS[@]}" "$@" --profile="$OUT/$label.json.gz" --execution_log_json_file="$W/x-$label.json" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label.log" | tr '\n' ' ')"
}
smoke_fn() {
  python3 -m py_compile "$L"/*.py
  test -f "$G/swiftpm_model.json"
  git clone --quiet --depth 1 --branch "$FV" https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true
  last 3 flutter --version
}
setup() {
  cp -R "$HEAD/rules_flutter/e2e/ios_spm_model" "$WS"; rm -rf "$WS"/bazel-*
  cp "$HEAD/rules_flutter/e2e/ios_pods/.bazelversion" "$WS/"
  python3 "$L/p20.py" setup "$WS" "$HEAD"
  cp "$G/pubspec.yaml" "$G/pubspec.lock" "$G/swiftpm_model.json" "$G/BUILD.bazel" "$WS/"
  python3 - "$G/MODULE.bazel" "$WS/MODULE.bazel" "$HEAD" <<'P'
import re, sys
g, out, head = sys.argv[1:]; t = open(g).read()
t = re.sub(r'path = "[^"]*/rules_dart"', 'path = "%s/rules_dart"' % head, t)
t = re.sub(r'path = "[^"]*/rules_flutter"', 'path = "%s/rules_flutter"' % head, t)
open(out, "w").write(t)
P
  cp "$G/main.dart" "$WS/lib/main.dart"
  python3 "$L/p20.py" device "$WS"
  cp "$G/Package.resolved" "$WS/ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved"
  cd "$WS"; last 3 flutter pub get
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude 'bazel-*' --exclude 'swiftpm_model.json' --exclude 'check_app.sh' --exclude 'e2e.yaml' --exclude 'actions_budget.txt' "$WS/" "$S/"
}
stock_kernel() { # first: cheap, and the yardstick of what a stock iOS build compiles
  local t0; t0=$(now); cd "$S"
  last 5 flutter build bundle --debug --target-platform=ios -v
  say "stock flutter build bundle --debug --target-platform=ios: $(since $t0) s"
  find .dart_tool/flutter_build -name '*.d' | head -20
  OP depfile "$OUT/stock-read.txt" $(find .dart_tool/flutter_build -name 'kernel_snapshot*.d')
  OP uris build/flutter_assets/kernel_blob.bin "$OUT/stock-dbg-kernel.txt"
  find .dart_tool/flutter_build -name 'dart_plugin_registrant.dart' -exec sh -c 'echo "== $1"; grep -E "^import|registerWith" "$1"' _ {} \; | head -60 || true
}
rules_dbg() {
  build dbg-clean "${DBG[@]}"
  OP compiled "$W/x-dbg-clean.json" "$OUT/rules-compiled.tsv"
  local app; rm -rf "$W/dbg"; mkdir -p "$W/dbg"; unzip -q "$(readlink -f "$WS/bazel-bin/app.ipa")" -d "$W/dbg"
  app=$(ls -d "$W"/dbg/Payload/*.app); find "$app" -name kernel_blob.bin -exec ls -l {} \;
  OP uris "$(find "$app" -name kernel_blob.bin | head -1)" "$OUT/rules-dbg-kernel.txt"
  find "$WS/bazel-bin" -name '*plugin_registrant*.dart' -exec sh -c 'echo "== $1"; grep -E "^import|registerWith" "$1"' _ {} \; | head -60 || true
  B aquery "${FLAGS[@]}" -c dbg --ios_multi_cpus=sim_arm64 'mnemonic("DartKernel", deps(//:app))' --output=summary 2>&1 | tail -8 || true
}
rules_rel() {
  build rel-clean "${REL[@]}"
  rm -rf "$W/rel"; mkdir -p "$W/rel"; unzip -q "$(readlink -f "$WS/bazel-bin/app_device.ipa")" -d "$W/rel"
  local app; app=$(ls -d "$W"/rel/Payload/*.app); ls -l "$app/Frameworks/App.framework/App"
  OP uris "$app/Frameworks/App.framework/App" "$OUT/rules-rel-aot.txt"
  python3 "$L/execlog.py" "$W/x-rel-clean.json" | grep -E 'Kernel|mnemonic|---' || true
}
tables() {
  test -f "$OUT/rules-compiled.tsv"
  OP table "$OUT/rules-compiled.tsv" stock_frontend_read="$OUT/stock-read.txt" stock_dbg_kernel="$OUT/stock-dbg-kernel.txt" rules_dbg_kernel="$OUT/rules-dbg-kernel.txt" rules_rel_aot="$OUT/rules-rel-aot.txt" | tee "$OUT/table.md" | tee -a "$GITHUB_STEP_SUMMARY"
  for f in stock-read stock-dbg-kernel rules-dbg-kernel rules-rel-aot; do [ -f "$OUT/$f.txt" ] && echo "$f: $(tr "\n" " " < "$OUT/$f.txt")" || true; done
}
smoke smoke_fn
section setup setup
section stock_kernel stock_kernel setup
section rules_dbg rules_dbg setup
if [ "$SECONDS" -lt 1250 ]; then section rules_rel rules_rel rules_dbg; else echo "rules_rel left out: $SECONDS s used"; fi
section tables tables rules_dbg
finish
