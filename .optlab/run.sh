#!/usr/bin/env bash
# L5 win-icons (eighth agent): is the Material icon font tree-shaken in a release Windows build, as on the other five
# platforms? e2e/windows_example (main's rules, Flutter 3.47.7) with two icons added, `bazel build -c opt //:app`, against
# stock `flutter build windows --release` of the same lib/ and pubspec in a `flutter create --platforms=windows` project.
set -euo pipefail
export GITHUB_WORKSPACE="${GITHUB_WORKSPACE//\\//}" RUNNER_TEMP="${RUNNER_TEMP//\\//}" MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1
export BASE="${BASE//\\//}" HEAD="${HEAD//\\//}"
for f in "$HOME/.bazelrc" "$(cygpath -u "$USERPROFILE")/.bazelrc"; do [ -f "$f" ] || touch "$f"; sed -i '/output_base/d' "$f"; done
export T=C:/w S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=1200 SMOKE_LIMIT=120
mkdir -p "$T" "$O"
. "$HEAD/.optlab/sections.sh"
say() { tee -a "$S"; }
W="$T/ws"; F="$T/flutter"
check() {
  bash -n "$HEAD/.optlab/run.sh"; rm -rf "$W"; cp -r "$BASE/rules_flutter/e2e/windows_example" "$W"; rm -f "$W/MODULE.bazel.lock"
  sed -i "s#path = \"../..\"#path = \"$BASE/rules_flutter\"#; s#path = \"../../../rules_dart\"#path = \"$BASE/rules_dart\"#" "$W/MODULE.bazel"
  grep -n "path = " "$W/MODULE.bazel"
  perl -0pi -e "s/child: Text\(\n            'Hello from rules_flutter!',/child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.add), Icon(Icons.home), Text(\n            'Hello from rules_flutter!',/; s/style: TextStyle\(fontSize: 32\),\n          \),/style: TextStyle(fontSize: 32),\n          )]),/" "$W/lib/main.dart"
  grep -n "Icons" "$W/lib/main.dart"
  printf 'startup --output_base=C:/o/a\ncommon --lockfile_mode=off\n' > "$W/.bazelrc.user"
}
rules() {
  local t=$SECONDS
  cd "$W"; last 5 bazel build -c opt //:app
  echo "rules: first -c opt //:app $((SECONDS - t)) s" | say
  echo "#### rules, -c opt //:app: icon fonts in the output" | say
  find -L bazel-bin -name "MaterialIcons-Regular.otf" -o -name "CupertinoIcons.ttf" 2> /dev/null | while read -r f; do echo "- $f: $(stat -c %s "$f") B, sha256 $(sha256sum "$f" | cut -c1-16)"; done | say
  bazel aquery -c opt 'mnemonic("FlutterAssets", deps(//:app))' --include_param_files --output=text > "$O/aq-assets.txt" 2> /dev/null || true
  echo "- FlutterAssets actions: $(grep -c 'Mnemonic: FlutterAssets' "$O/aq-assets.txt" || true); with --tree-shake-icons: $(grep -c -- '--tree-shake-icons' "$O/aq-assets.txt" || true); --platform / --mode / icon input: $(grep -oE -- '--(platform|mode)[= ][a-z]+|--(recorded-uses|app-dill)[= ][^ ]+' "$O/aq-assets.txt" | sort -u | tr '\n' ' ')" | say
  find "$(bazel info output_base 2> /dev/null)/external" -name "MaterialIcons-Regular.otf" 2> /dev/null | head -3 | while read -r f; do echo "- SDK font (unshaken): $(stat -c %s "$f") B"; done | say
  bazel shutdown
}
stock() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  export PATH="$(cygpath -u "$F")/bin:$PATH"; command -v flutter; flutter config --no-analytics > /dev/null 2>&1 || true
  cd "$T"; rm -rf stock; last 2 flutter create --platforms=windows --project-name windows_example stock
  cp "$W/lib/main.dart" stock/lib/main.dart; cp "$W/pubspec.yaml" "$W/pubspec.lock" stock/
  cd stock; last 2 flutter pub get; flutter build windows --release > "$O/stock-win.log" 2>&1 || { tail -60 "$O/stock-win.log"; return 1; }
  grep -i "tree-shaken" "$O/stock-win.log" | say || true
  echo "stock: flutter build windows --release $((SECONDS - t)) s (with clone)" | say
  find build/windows -name "MaterialIcons-Regular.otf" -o -name "CupertinoIcons.ttf" | while read -r f; do echo "- stock $f: $(stat -c %s "$f") B, sha256 $(sha256sum "$f" | cut -c1-16)"; done | say
  f=$(find build/windows -name "MaterialIcons-Regular.otf" | head -1); if cmp -s "$f" "$W/bazel-bin/app/app/data/flutter_assets/fonts/MaterialIcons-Regular.otf"; then echo "- rules and stock MaterialIcons: SAME BYTES" | say; else echo "- rules and stock MaterialIcons: differ" | say; fi
}
smoke check
section rules rules
section stock stock
finish
