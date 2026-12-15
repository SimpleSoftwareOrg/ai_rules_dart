#!/usr/bin/env bash
# L7 stock-android: the release APK and AAB of e2e/android_template (the app of `flutter create`) from Bazel (main) and from
# stock `flutter build apk|appbundle --release` (Flutter 3.50.1, Gradle): what each holds, where they differ; the phases
# of Bazel's clean build.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
T="$BASE/rules_flutter/e2e/android_template"; S="$RUNNER_TEMP/stock/android_template"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH"

check() {
  for f in zipcmp elfcmp prof; do python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/$f.py"; done
  test -f "$T/android/app/build.gradle.kts"; java -version 2>&1 | head -2; echo "JAVA_HOME=${JAVA_HOME:-}"
}
bazel_side() {
  cd "$T"; local t=$SECONDS
  last 5 bazel build -c opt --profile="$O/bazel-clean.json.gz" //:android_release_apk //:android_release_bundle
  echo "Bazel clean release APK + AAB (with fetches): $((SECONDS - t)) s"
  python3 "$L/prof.py" "$O/bazel-clean.json.gz" --top 40
  cp bazel-bin/android_release_apk.apk "$O/bazel.apk"; cp bazel-bin/android_release_bundle.aab "$O/bazel.aab"
  # A second clean build with the downloads in the repository cache: the build itself.
  bazel clean; t=$SECONDS
  last 3 bazel build -c opt --profile="$O/bazel-clean2.json.gz" //:android_release_apk //:android_release_bundle
  echo "Bazel clean release APK + AAB, repository cache warm: $((SECONDS - t)) s"
  python3 "$L/prof.py" "$O/bazel-clean2.json.gz" --top 40
  bazel shutdown
}
stock_side() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; echo "Flutter set up in $((SECONDS - t)) s"
  mkdir -p "$(dirname "$S")"; cp -r "$T" "$S"; cd "$S"; rm -rf bazel-* .bazelrc.user
  t=$SECONDS; last 15 flutter build apk --release; echo "stock flutter build apk --release (first, with downloads): $((SECONDS - t)) s"
  t=$SECONDS; last 15 flutter build appbundle --release; echo "stock flutter build appbundle --release (after the APK): $((SECONDS - t)) s"
  cp build/app/outputs/flutter-apk/app-release.apk "$O/stock.apk"; cp build/app/outputs/bundle/release/app-release.aab "$O/stock.aab"
  ls -la build/app/outputs/flutter-apk build/app/outputs/bundle/release
  # The same build again, Gradle's daemon warm and nothing changed, then after a clean.
  t=$SECONDS; last 3 flutter build apk --release; echo "stock apk again, no change: $((SECONDS - t)) s"
  flutter clean > /dev/null; t=$SECONDS; last 3 flutter build apk --release; echo "stock apk after flutter clean (daemon warm): $((SECONDS - t)) s"
}
compare() {
  python3 "$L/zipcmp.py" "bazel=$O/bazel.apk" "stock=$O/stock.apk"
  python3 "$L/zipcmp.py" "bazel=$O/bazel.aab" "stock=$O/stock.aab"
  python3 "$L/elfcmp.py" "bazel=$O/bazel.apk" "stock=$O/stock.apk" lib/arm64-v8a/libapp.so lib/arm64-v8a/libflutter.so lib/armeabi-v7a/libapp.so lib/x86_64/libapp.so
  python3 "$L/elfcmp.py" "bazel=$O/bazel.aab" "stock=$O/stock.aab" base/lib/arm64-v8a/libapp.so base/lib/arm64-v8a/libflutter.so
  for f in bazel stock; do unzip -l "$O/$f.aab" | grep -i "BUNDLE-METADATA" | sed "s|^|$f: |"; done
}

smoke check
section bazel bazel_side
section stock stock_side
section compare compare bazel stock
finish
