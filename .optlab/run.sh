#!/usr/bin/env bash
# L7 l8split: L8 of a release build that shrinks, split so that Bazel can skip it. Today one RdfL8 action takes R8's whole
# dex output (and mapping), so it re-runs after every code edit that R8 re-runs for, although its result depends only on
# the keep rules traced from that dex and on R8's map id. Variant B (this branch, flag l8_split=true): RdfL8Desugar
# (the library to class files, app-independent), RdfL8Trace (keep rules + map id from the app's dex), RdfL8 (only the
# library, the rules, the id, the profile), RdfL8Mapping (cat of R8's mapping and L8's part). Variant A: the flag false =
# main's single action (code path unchanged). One workspace, one Bazel server, strictly alternating A B with a Kotlin edit
# before every build: the 20-plugin app of optlab/L7/plugins20 (.optlab/p20gen), -c opt //:app_release_apk, Flutter 3.47.7.
# Edit kinds: str (a string literal in lab_plugin's Kotlin) and line (a comment line inserted above a method: shifts lines).
# Identity: APK, AAB and the retrace mapping of A and B compared byte for byte, before and after the edits.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1100
E="$HEAD/rules_flutter/e2e"; P10="$E/android_plugins"; P="$E/android_plugins20"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH"
KT="$P/packages/lab_plugin/android/src/main/kotlin/dev/rdf/lab_plugin/LabPlugin.kt"
FLAG="--@rules_flutter//flutter/private/android_model:l8_split"
ROWS="$O/rows.jsonl"; : > "$ROWS"
now() { date +%s.%N; }

check() { java -version 2>&1 | head -1; test -f "$HEAD/.optlab/p20gen/android_model.json"; python3 -m py_compile "$L/l8prof.py" "$L/pairs.py"; }

flutter_sdk() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 2 flutter --version; echo "Flutter: $((SECONDS - t)) s"
  cp -r "$P10" "$P"; cd "$P"; rm -rf bazel-*
  cp -r "$HEAD/.optlab/p20gen/." "$P/"
  test -f "$KT"
  t=$SECONDS; last 2 flutter pub get; echo "pub get: $((SECONDS - t)) s"
}

side_flag() { if [ "$1" = A ]; then echo "$FLAG=false"; else echo "$FLAG=true"; fi; }
bb() { # bb SIDE TAG TARGETS...: bazel build -c opt with the side's flag and a profile; prints wall and the profile's numbers
  local side=$1 tag=$2 t rc=0; shift 2; t=$(now)
  (cd "$P" && bazel build -c opt "$(side_flag "$side")" --profile="$O/p-$tag.json.gz" "$@") > "$O/b-$tag.log" 2>&1 || rc=$?
  if [ "$rc" != 0 ]; then tail -100 "$O/b-$tag.log"; echo "FAILED $tag ($rc)"; return 1; fi
  local w; w=$(python3 -c "print(f'{$(now) - $t:.2f}')")
  echo "$tag $side: $w s wall; $(grep -E 'processes' "$O/b-$tag.log" | tail -1); $(python3 "$L/l8prof.py" "$O/p-$tag.json.gz")"
  echo "$w" > "/tmp/wall-$tag"
}
kedit_str() {
  python3 - "$KT" "$1" <<'Q'
import re, sys; p, i = sys.argv[1:]; s = open(p).read(); s2 = re.sub(r'"Android [^"$]*\$', f'"Android lab{i} $', s, count=1)
assert s2 != s, "no Android string in LabPlugin.kt"; open(p, "w").write(s2)
Q
}
kedit_line() {
  python3 - "$KT" "$1" <<'Q'
import sys; p, i = sys.argv[1:]; s = open(p).read(); a = "    override fun onMethodCall("
assert a in s; open(p, "w").write(s.replace(a, f"    // lab line {i}\n" + a, 1))
Q
}
h() { sha256sum "$1" 2> /dev/null | cut -c1-12 || echo none; }
state() { # what L8 read and wrote, per side
  local b="$P/bazel-bin"
  echo "l8zip=$(h "$b/app_release_desugared_lib_dex.zip") split_zip=$(h "$b/app_release_desugared_lib_dex_split.zip") keep=$(h "$b/app_release_desugared_lib_dex_split/keep_rules.txt") id=$(cat "$b/app_release_desugared_lib_dex_split/map_id.txt" 2> /dev/null) r8map=$(h "$b/app_release_r8/mapping.txt")"
}

warm() {
  bb A warm-A //:app_release_apk
  python3 "$L/prof.py" "$O/p-warm-A.json.gz" --top 15
  bb B warm-B //:app_release_apk
  python3 "$L/prof.py" "$O/p-warm-B.json.gz" --top 8
  state
  ls "$P/bazel-bin" | grep -i "r8\|desugared" | head -20
}

identity() { # identity TAG: A and B on the same sources; APK, AAB, mapping, L8 profile compared
  local tag=$1 s f
  for s in A B; do
    bb "$s" "id$tag-$s" //:app_release_apk //:app_release_bundle //:app_release_mapping
    mkdir -p "/tmp/id$tag-$s"
    cp -L "$P/bazel-bin/app_release_apk.apk" "$P/bazel-bin/app_release_bundle.aab" "/tmp/id$tag-$s/" 2> /dev/null || ls "$P/bazel-bin" | grep -E "\.apk$|\.aab$"
    for f in $(cd "$P" && bazel cquery -c opt "$(side_flag "$s")" --output=files //:app_release_mapping 2> /dev/null); do cp -L "$P/$f" "/tmp/id$tag-$s/mapping.txt"; echo "mapping of $s: $f"; done
    state
  done
  ls -l "/tmp/id$tag-A" "/tmp/id$tag-B"
  local bad=0
  for f in $(ls "/tmp/id$tag-A"); do
    if cmp "/tmp/id$tag-A/$f" "/tmp/id$tag-B/$f"; then echo "SAME $f $(h "/tmp/id$tag-A/$f")"; else echo "DIFFERENT $f"; bad=1; fi
  done
  [ "$(ls "/tmp/id$tag-A" | wc -l)" -ge 3 ] || { echo "missing outputs"; bad=1; }
  if [ "$bad" = 1 ]; then
    for s in A B; do mkdir -p "/tmp/x$tag-$s"; (cd "/tmp/x$tag-$s" && unzip -q -o "/tmp/id$tag-$s/app_release_apk.apk"); done
    diff -r "/tmp/x$tag-A" "/tmp/x$tag-B" | head -20
    diff "/tmp/id$tag-A/mapping.txt" "/tmp/id$tag-B/mapping.txt" | head -20
    mkdir -p "$O/id$tag"; cp -r "/tmp/id$tag-A" "/tmp/id$tag-B" "$O/id$tag/" || true
  fi
  return "$bad"
}
identity0() { identity 0; }
identity1() { identity 1; }

ab() {
  local i=0 kind s tag
  for kind in str str str str str line line line; do
    i=$((i + 1))
    for s in $(if [ $((i % 2)) = 1 ]; then echo A B; else echo B A; fi); do
      tag="$kind$i-$s"
      if [ "$kind" = str ]; then kedit_str "$i$s"; else kedit_line "$i$s"; fi
      bb "$s" "$tag" //:app_release_apk
      echo "  $(state)"
      python3 - "$O/p-$tag.json.gz" "$i" "$kind" "$s" "$(cat "/tmp/wall-$tag")" "$L/l8prof.py" >> "$ROWS" <<'Q'
import json, subprocess, sys
prof, i, kind, side, wall, tool = sys.argv[1:]
r = json.loads(subprocess.check_output([sys.executable, tool, prof]))
r.update(pair=int(i), kind=kind, side=side, wall=float(wall)); r["wall_minus_r8"] = r["wall"] - r["r8"]; r["cp_minus_r8"] = r["cp"] - r["r8"]
print(json.dumps(r))
Q
    done
  done
  python3 "$L/pairs.py" "$ROWS" wall cp wall_minus_r8 cp_minus_r8 l8_family r8 analysis | tee -a "$GITHUB_STEP_SUMMARY"
}

smoke check
section flutter_sdk flutter_sdk
section warm warm flutter_sdk
section identity0 identity0 warm
section ab ab warm
section identity1 identity1 warm
finish
