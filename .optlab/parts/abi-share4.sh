# Android AOT: one kernel and one asset bundle for all ABIs (B) against one per ABI (A): why the libraries differ, and the time.
PA="$BASE/rules_flutter/e2e/android_plugins" PB="$HEAD/rules_flutter/e2e/android_plugins"; cp ~/.bazelrc /tmp/rc; echo "common --remote_download_outputs=all" >> ~/.bazelrc
for s in A B; do d=P$s; cd "${!d}"; bz build -c dbg //:app_release_apk; mkdir -p "/tmp/k/$s"
  find -L bazel-out/ -name "counter*.dill" -not -path "*/external/*" 2>/dev/null | while read -r f; do echo "$s $f $(stat -Lc %s "$f") $(sha256sum < "$f" | cut -c1-12)"; done
  f=$(find -L bazel-out/ -name "counter*.dill" -path "*arm64*" 2>/dev/null | head -1); [ -n "$f" ] || f=$(find -L bazel-out/ -name "counter*.dill" 2>/dev/null | head -1); cp -L "$f" "/tmp/k/$s/k.dill"; unzip -oqj bazel-bin/app_release_apk.apk lib/arm64-v8a/libapp.so -d "/tmp/k/$s"; bazel shutdown; done
python3 "$L/dilldiff.py" /tmp/k/A/k.dill /tmp/k/B/k.dill /tmp/k/A/libapp.so /tmp/k/B/libapp.so 2>&1 | cut -c1-1500 | sum
cp /tmp/rc ~/.bazelrc; E1='sed -i "s|^void main() {.*|void main() { print('"'"'edit $RANDOM$RANDOM'"'"');|" lib/main.dart'
export VARIANTS="A=$PA B=$PB"; python3 "$L/blocks.py" "Release APK (3 ABIs) after a Dart edit" 6 1 "$E1" "bazel build --disk_cache= -c dbg //:app_release_apk"
d="$PB"; cd "$d"; eval "$E1"; bz build --disk_cache= -c dbg --profile="$O/edit-release-B.json.gz" //:app_release_apk; python3 "$L/prof.py" "$O/edit-release-B.json.gz" | head -12 | sum; bazel shutdown
