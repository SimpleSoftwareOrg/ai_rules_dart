# The whole debug APK after a Dart edit: the kernel packed from where it is (B) against an assets directory and a zip part that hold a copy (A).
PA="$BASE/rules_flutter/e2e/android_plugins" PB="$HEAD/rules_flutter/e2e/android_plugins"
for s in A B; do d=P$s; cd "${!d}"; bz build -c dbg //:app //:app_apk //:app_bundle
  python3 - "$s" bazel-bin/app_apk.apk bazel-bin/app_bundle.aab <<'P'
import sys, zipfile, os
for f in sys.argv[2:]:
    z = zipfile.ZipFile(f); open(f"/tmp/{sys.argv[1]}-{os.path.basename(f)}.txt", "w").writelines(sorted(f"{i.filename} {i.file_size} {i.compress_size} {i.compress_type} {i.CRC:08x}\n" for i in z.infolist())); print(sys.argv[1], f, os.path.getsize(f), len(z.infolist()))
P
done 2>&1 | sum
for f in app_apk.apk app_bundle.aab; do cmp "/tmp/A-$f.txt" "/tmp/B-$f.txt" && echo "$f: the same entries, sizes, compression and CRCs" | sum || diff "/tmp/A-$f.txt" "/tmp/B-$f.txt" | head -20 | sum; done
E1='sed -i "s|^void main() {.*|void main() { print('"'"'edit $RANDOM$RANDOM'"'"');|" lib/main.dart'
for t in "//:app //:app_apk"; do python3 "$AB" --name "Dart edit, bazel build $t" --pairs 12 --warmup 2 --prep-a "cd $PA; $E1" --prep-b "cd $PB; $E1" \
  --a "cd $PA; bazel build --disk_cache= -c dbg $t" --b "cd $PB; bazel build --disk_cache= -c dbg $t"; done
for s in A B; do d=P$s; cd "${!d}"; eval "$E1"; bz build --disk_cache= -c dbg --profile="$O/edit-$s.json.gz" //:app_apk; echo "#### Dart edit, $s" | sum; python3 "$L/prof.py" "$O/edit-$s.json.gz" | sum; done
