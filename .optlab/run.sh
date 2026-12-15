#!/usr/bin/env bash
# L7 parity-android: the release APK and AAB of the same app from the rules (main) and from stock `flutter build apk|appbundle
# --release`, compared entry by entry (lib/parity.py: manifest items, resources, res/ and assets/, dex classes and counts, native
# libraries stripped and 16 KB aligned, signing schemes, BundleConfig, APK sets from bundletool; lib/r8cmp.py: R8's keep rules
# and mapping coverage). First the 20-plugin app of optlab/L7/plugins20 (.optlab/p20gen, Flutter 3.47.7), then
# e2e/android_template (`flutter create`, Flutter 3.50.1).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
source "$L/sides.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
E="$HEAD/rules_flutter/e2e"; P="$E/android_plugins20"; T="$E/android_template"; TS="$RUNNER_TEMP/w/android_template"
BT="$ANDROID_HOME/build-tools/36.0.0"; BTJ="$RUNNER_TEMP/bundletool.jar"; KS="$RUNNER_TEMP/lab.keystore"

check() {
  for f in parity r8cmp zipcmp prof; do python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/$f.py"; done
  ls "$BT/aapt2" "$BT/apksigner" "$BT/zipalign"; java -version 2>&1 | head -1
  curl -fsSL -o "$BTJ" https://github.com/google/bundletool/releases/download/1.18.1/bundletool-all-1.18.1.jar
  java -jar "$BTJ" version
  keytool -genkeypair -keystore "$KS" -storepass android -keypass android -alias androiddebugkey -dname "CN=Android Debug,O=Android,C=US" \
    -keyalg RSA -keysize 2048 -validity 10000 > /dev/null 2>&1
  test -f "$KS"; test -f "$HEAD/.optlab/p20gen/android_model.json"
}

sdk() { # sdk VERSION
  local f="$RUNNER_TEMP/flutter-$1" t=$SECONDS
  git clone -q --depth 1 -b "$1" https://github.com/flutter/flutter.git "$f"
  "$f/bin/flutter" config --no-analytics > /dev/null 2>&1 || true; "$f/bin/flutter" --disable-analytics > /dev/null 2>&1 || true
  last 2 "$f/bin/flutter" --version; echo "Flutter $1: $((SECONDS - t)) s"
}

p20_setup() {
  sdk 3.47.7
  cp -r "$E/android_plugins" "$P"; cd "$P"; rm -rf bazel-*
  cp -r "$HEAD/.optlab/p20gen/." "$P/"
  last 2 "$RUNNER_TEMP/flutter-3.47.7/bin/flutter" pub get
}
t_setup() {
  sdk 3.50.1
  mkdir -p "$(dirname "$TS")"; cp -r "$T" "$TS"; cd "$TS"; rm -rf bazel-* .bazelrc.user
}

bazel_side() { # bazel_side DIR TAG APK_TARGET AAB_TARGET
  local d=$1 tag=$2 t=$SECONDS; cd "$d"; touch "$RUNNER_TEMP/$tag.stamp"
  last 5 bazel build -c opt --profile="$O/$tag-bazel.json.gz" "$3" "$4"
  echo "$tag Bazel clean release APK + AAB: $((SECONDS - t)) s"
  python3 "$L/prof.py" "$O/$tag-bazel.json.gz" --top 15 || true
  local apk aab; apk=$(bazel cquery -c opt --output=files "$3" 2> /dev/null | grep '\.apk$' | head -1); aab=$(bazel cquery -c opt --output=files "$4" 2> /dev/null | grep '\.aab$' | head -1)
  echo "outputs: $apk $aab"; cp "$apk" "$O/$tag-bazel.apk"; cp "$aab" "$O/$tag-bazel.aab"
  # R8's reports: every R8 action writes them (an output group nobody builds by default, but the action writes all its outputs).
  local i=0 m
  while read -r m; do
    i=$((i + 1)); mkdir -p "$O/$tag-bazel-r8/$i"; cp "$(dirname "$m")"/*.txt "$O/$tag-bazel-r8/$i/"; echo "R8 reports $i: $(dirname "$m")"
  done < <(find bazel-out/ -path '*/mapping.txt' -newer "$RUNNER_TEMP/$tag.stamp" 2> /dev/null | grep -v '/external/' || true)
  find bazel-out/ -name 'mapping.txt' 2> /dev/null | head -20 || true
  bazel shutdown
}
stock_side() { # stock_side DIR TAG VERSION
  local d=$1 tag=$2 fl="$RUNNER_TEMP/flutter-$3/bin/flutter" t=$SECONDS; cd "$d"
  last 6 "$fl" build apk --release; echo "$tag stock apk: $((SECONDS - t)) s"; t=$SECONDS
  last 6 "$fl" build appbundle --release; echo "$tag stock appbundle: $((SECONDS - t)) s"
  cp build/app/outputs/flutter-apk/app-release.apk "$O/$tag-stock.apk"; cp build/app/outputs/bundle/release/app-release.aab "$O/$tag-stock.aab"
  mkdir -p "$O/$tag-stock-r8"; cp build/app/outputs/mapping/release/*.txt "$O/$tag-stock-r8/" || true; ls -la build/app/outputs/mapping/release/ || true
  ls build/app/outputs/ build/app/intermediates/ 2> /dev/null | head -80 || true
  # Gradle's merged manifest and the native libraries as merged, for the cause of a difference.
  find build/app/intermediates -path '*release*' -name AndroidManifest.xml 2> /dev/null | head -20 || true
  mkdir -p "$O/$tag-stock-gradle"; cp "$(find build/app/intermediates/merged_manifests -name AndroidManifest.xml | head -1)" "$O/$tag-stock-gradle/merged-AndroidManifest.xml" || true
  cp build/app/outputs/logs/manifest-merger-release-report.txt "$O/$tag-stock-gradle/" 2> /dev/null || true
  (cd android && ./gradlew --stop > /dev/null 2>&1) || true; pkill -f GradleDaemon || true; pkill -f KotlinCompileDaemon || true
}
compare() { # compare TAG
  local tag=$1
  python3 "$L/parity.py" "$O/$tag-dumps" "$BT" "$BTJ" "$KS" "bazel=$O/$tag-bazel.apk" "stock=$O/$tag-stock.apk" | tee "$O/$tag-apk.md"
  python3 "$L/parity.py" "$O/$tag-dumps" "$BT" "$BTJ" "$KS" "bazel=$O/$tag-bazel.aab" "stock=$O/$tag-stock.aab" | tee "$O/$tag-aab.md"
  local r
  for r in "$O/$tag-bazel-r8"/*/; do
    echo "== R8 reports $r against stock"; python3 "$L/r8cmp.py" "bazel=$r" "stock=$O/$tag-stock-r8" | tee -a "$O/$tag-r8.md" || true
  done
}

p20_bazel() { bazel_side "$P" p20 //:app_release_apk //:app_release_bundle; }
p20_stock() { stock_side "$P" p20 3.47.7; }
p20_compare() { compare p20; }
t_bazel() { bazel_side "$T" tpl //:android_release_apk //:android_release_bundle; }
t_stock() { stock_side "$TS" tpl 3.50.1; }
t_compare() { compare tpl; }

smoke check
section p20_setup p20_setup
section p20_bazel p20_bazel p20_setup
section p20_stock p20_stock p20_setup
section p20_compare p20_compare p20_bazel p20_stock
section t_setup t_setup
section t_bazel t_bazel t_setup
section t_stock t_stock t_setup
section t_compare t_compare t_bazel t_stock
finish
