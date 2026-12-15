# Android edit loops on main (e2e/android_plugins): which actions re-run after each kind of edit, and which of them left
# their outputs byte-identical. One clean build first (its phases), then one build per edit, each with an execution log.
# Usage: loops.sh NAME "BAZEL FLAGS AND TARGETS"
set -euo pipefail
name="$1"; flags="$2"; L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; W="$BASE/rules_flutter/e2e/android_plugins"
cd "$W"
git checkout -q -- . ; git clean -qfd .
# An asset the pubspec names, so that an asset edit has something to change.
mkdir -p assets; echo "asset 0" > assets/data.txt
python3 - <<'P'
p = open("pubspec.yaml").read(); assert "\nflutter:\n" in p
open("pubspec.yaml", "w").write(p.replace("\nflutter:\n", "\nflutter:\n  assets:\n    - assets/data.txt\n", 1))
b = open("BUILD.bazel").read(); s = '    pub_packages = "@deps//packages",\n'; assert s in b
open("BUILD.bazel", "w").write(b.replace(s, s + '    pubspec_srcs = ["assets/data.txt"],\n', 1))
P
cp lib/main.dart /tmp/main.orig; cp BUILD.bazel /tmp/build.orig
KT=android/app/src/main/kotlin/dev/rdf/counter/MainActivity.kt; MF=android/app/src/main/AndroidManifest.xml
logs=(); times=""
build() { # STEP
  local t0 t1 rc=0
  t0=$(date +%s.%N)
  bazel build --disk_cache= $flags --profile="$O/$name-$1.json.gz" --execution_log_json_file="/tmp/$name-$1.json" > "/tmp/$name-$1.log" 2>&1 || rc=$?
  t1=$(date +%s.%N)
  if [ $rc != 0 ]; then cp "/tmp/$name-$1.log" "$O/failed-$name-$1.log"; echo "STEP $1 FAILED ($rc)"; tail -60 "/tmp/$name-$1.log"; return 0; fi
  logs+=("$1=/tmp/$name-$1.json"); times="$times| $1 | $(python3 -c "print(f'{$t1-$t0:.2f}')") |
"
  echo "step $1: $(python3 -c "print(f'{$t1-$t0:.2f}')") s"
}
edit_plugin_out() {
  python3 - <<'P'
m = open("lib/main.dart").read().split("\n")
m = [l for l in m if "package:url_launcher/" not in l]
i = next(k for k, l in enumerate(m) if "canLaunchUrl" in l) - 1
assert m[i].strip() == "try {"; del m[i:i + 6]
open("lib/main.dart", "w").write("\n".join(m))
b = open("BUILD.bazel").read(); s = '        "@deps//:url_launcher",\n'; assert s in b; open("BUILD.bazel", "w").write(b.replace(s, ""))
P
}
build clean
python3 "$L/prof.py" "$O/$name-clean.json.gz" --top 40
build noop
n=1
for round in 1 2; do
  sed -i "s|rdf-dart-[0-9]*|rdf-dart-$n$round|" lib/main.dart; build "dart_body_$round"
  echo "int rdfApi$n$round() => $n$round;" >> lib/main.dart; build "dart_api_$round"
  echo "asset $n$round" > assets/data.txt; build "asset_$round"
  sed -i "s|rdf-kt-[0-9]*|rdf-kt-$n$round|" "$KT"; build "kotlin_body_$round"
  echo "// comment $n$round" >> "$KT"; build "kotlin_comment_$round"
  sed -i "s|android:label=\"counter[0-9]*\"|android:label=\"counter$n$round\"|" "$MF"; build "manifest_$round"
  sed -i "s|^version: .*|version: 1.0.$round+$((round + 1))|" pubspec.yaml; build "version_$round"
  [ "$round" = 2 ] || [ -z "${ONE_ROUND:-}" ] || break
done
cp lib/main.dart /tmp/main.edited; cp BUILD.bazel /tmp/build.edited
edit_plugin_out; build plugin_removed
cp /tmp/main.edited lib/main.dart; cp /tmp/build.edited BUILD.bazel; build plugin_added
bazel shutdown
printf '\n#### %s: wall time of each build (s)\n\n| step | s |\n|---|---|\n%s\n' "$name" "$times"
python3 "$L/editlog.py" "${logs[@]}"
rm -f /tmp/$name-*.json
