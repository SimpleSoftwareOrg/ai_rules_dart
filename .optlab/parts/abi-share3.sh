# Android AOT with code assets: one kernel (with the mapping of all ABIs) and one asset bundle (B) against one per ABI (A). Bytes, time.
PA="$BASE/rules_flutter/e2e/android_plugins" PB="$HEAD/rules_flutter/e2e/android_plugins"; mkdir -p /tmp/cmp
for s in A B; do d=P$s; cd "${!d}"; bz build -c dbg //:app_release_apk //:app_release_bundle
  for f in $(find -L bazel-bin/ -maxdepth 1 \( -name "app_release*.apk" -o -name "app_release*.aab" \) | sort); do n=$(basename "$f"); cp -L "$f" "/tmp/cmp/$s-$n"; unzip -v "/tmp/cmp/$s-$n" | awk 'NF==8{print $8,$1,$7}' | sort > "/tmp/cmp/$s-$n.txt"; done
  find -L bazel-out/ -maxdepth 6 -name "*native_assets*.json" 2>/dev/null | while read -r f; do echo "$s $(basename "$(dirname "$f")")/$(basename "$f"): $(head -c 400 "$f")"; done | sort -u | head -12; bazel shutdown; done
for f in /tmp/cmp/A-*; do b=${f/A-/B-}; case "$f" in *.txt) echo "entries of $(basename "${f#*/A-}") that differ: $(diff "$f" "$b" | grep -c '^[<>]' || true) of $(wc -l < "$f")"; diff "$f" "$b" | head -8 || true;; *) cmp "$f" "$b" && echo "byte-identical: $(basename "${f#*/A-}") $(stat -c %s "$f")" || true;; esac; done | sum
E1='sed -i "s|^void main() {.*|void main() { print('"'"'edit $RANDOM$RANDOM'"'"');|" lib/main.dart'
export VARIANTS="A=$PA B=$PB"; python3 "$L/blocks.py" "Release APK (3 ABIs) after a Dart edit" 6 1 "$E1" "bazel build --disk_cache= -c dbg //:app_release_apk"
for s in A B; do d=P$s; cd "${!d}"; eval "$E1"; bz build --disk_cache= -c dbg --profile="$O/edit-release-$s.json.gz" //:app_release_apk; echo "#### Release APK after a Dart edit, $s" | sum; python3 "$L/prof.py" "$O/edit-release-$s.json.gz" | head -16 | sum; git -C "$PWD" checkout -q -- lib/main.dart; bazel shutdown; done
