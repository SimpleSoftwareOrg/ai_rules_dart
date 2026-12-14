#!/usr/bin/env bash
# An Android AOT build: one whole-program kernel and one asset bundle for every ABI (B) against one per ABI (A).
set -euo pipefail
source "$HEAD/.optlab/lib/sides.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"; source "$L/setup.sh"
echo "build --disk_cache=/tmp/disk" >> ~/.bazelrc
bz() { bazel "$@" >/tmp/b.log 2>&1 || { tail -80 /tmp/b.log; exit 1; }; }
TA="$BASE/rules_flutter/e2e/android_template" TB="$HEAD/rules_flutter/e2e/android_template"
PA="$BASE/rules_flutter/e2e/android_plugins" PB="$HEAD/rules_flutter/e2e/android_plugins"
# 1. An app without code assets: are the ABIs' kernels one file, and is the machine code the same?
BUN="//:android_release_bundle_armeabi_v7a //:android_release_bundle_arm64_v8a //:android_release_bundle_x86_64"
for s in A B; do d=T$s; cd "${!d}"; bz build -c opt $BUN
  echo "#### android_template, $s: kernels, AOT libraries, assets" | sum
  (cd -P bazel-out && for f in $(find . \( -name "app*.dill" -o -name app.so \) -not -path "*/external/*" | sort); do echo "    $(sha256sum "$f" | cut -c1-16) $(stat -c %s "$f") $f"; done
   for t in $(find . -type d -name "app*flutter_assets" -not -path "*/external/*" | sort); do echo "    $(cd "$t" && find . -type f | sort | xargs sha256sum | sha256sum | cut -c1-16) tree $t"; done) | sum
  bazel clean --expunge
done
# 2. The app with nine plugins and code assets: a clean release build.
for s in A B; do d=P$s; cd "${!d}"; bz build -c dbg --profile="$O/clean-release-$s.json.gz" //:app_release_apk //:app_release_bundle
  echo "#### android_plugins, clean release build, $s (B reads A's disk cache)" | sum; python3 "$L/prof.py" "$O/clean-release-$s.json.gz" | head -24 | sum
  mkdir -p /tmp/apk; cp -L bazel-bin/app_release_apk.apk /tmp/apk/$s.apk; unzip -v /tmp/apk/$s.apk | awk 'NF==8{print $8,$1,$7}' | sort > /tmp/apk/$s.txt; unzip -p /tmp/apk/$s.apk assets/flutter_assets/NativeAssetsManifest.json | sum; echo | sum
  bazel shutdown
done
{ echo "Entries of the release APK that differ (name size crc):"; echo '```'; diff /tmp/apk/A.txt /tmp/apk/B.txt || true; wc -l < /tmp/apk/B.txt; echo '```'; } | sum
cd "$PB"; bazel test -c dbg //:app_release_test //:app_release_armeabi_v7a_test //:app_release_x86_64_test //:app_test 2>&1 | tail -15 | sum
cd "$HEAD/rules_flutter"; bazel test //flutter/private/android_model/... //flutter/tests:all --test_tag_filters=-manual 2>&1 | tail -40 | grep -v "PASSED" | sum; bazel shutdown; cd "$PB"; bazel shutdown
# 3. The release build after a Dart edit, then the debug build after a pubspec edit (the asset bundle runs).
E1='sed -i "s|^void main() {.*|void main() { print('"'"'edit $RANDOM$RANDOM'"'"');|" lib/main.dart'
python3 "$AB" --name "Release APK after a Dart edit" --pairs 5 --warmup 1 --prep-a "cd $PA; $E1" --prep-b "cd $PB; $E1" \
  --a "cd $PA; bazel build --disk_cache= -c dbg //:app_release_apk" --b "cd $PB; bazel build --disk_cache= -c dbg //:app_release_apk"
for s in A B; do d=P$s; cd "${!d}"; echo "void extra$RANDOM() {}" >> lib/main.dart; eval "$E1"; bz build --disk_cache= -c dbg --profile="$O/edit-release-$s.json.gz" //:app_release_apk; echo "#### Release APK after a Dart edit, $s" | sum; python3 "$L/prof.py" "$O/edit-release-$s.json.gz" | sum; done
for s in A B; do d=P$s; cd "${!d}"; bazel shutdown; bz build -c dbg //:app; done
E2='echo "# $RANDOM$RANDOM" >> pubspec.yaml'
python3 "$AB" --name "Debug split APKs after a pubspec edit" --pairs 10 --warmup 2 --prep-a "cd $PA; $E2" --prep-b "cd $PB; $E2" \
  --a "cd $PA; bazel build --disk_cache= -c dbg //:app" --b "cd $PB; bazel build --disk_cache= -c dbg //:app"
for s in A B; do d=P$s; cd "${!d}"; eval "$E2"; bz build --disk_cache= -c dbg --profile="$O/edit-pubspec-$s.json.gz" //:app; echo "#### Debug after a pubspec edit, $s" | sum; python3 "$L/prof.py" "$O/edit-pubspec-$s.json.gz" | sum; done
df -h / | sum
