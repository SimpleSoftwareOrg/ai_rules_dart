#!/usr/bin/env bash
# Fetching the Flutter SDK repositories: serial against parallel downloads, and what a prebuilt asset tool still fetches.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
LOCK="$BASE/rules_flutter/e2e/android_plugins/pubspec.lock"
app() {
  mkdir -p "$1/app/lib" "$1/app/test"
  cat >"$1/app/BUILD.bazel" <<'EOB'
load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")
flutter_library(name = "lib", srcs = ["lib/a.dart"], package_name = "lab", deps = ["@h0//:flutter"])
flutter_test(name = "t", package_name = "lab", size = "medium", main = "test/a_test.dart", deps = [":lib", "@h0//:flutter", "@h0//:flutter_test"])
EOB
  echo "import 'package:flutter/material.dart'; Widget w() => const Text('x', textDirection: TextDirection.ltr);" >"$1/app/lib/a.dart"
  cat >"$1/app/test/a_test.dart" <<'EOB'
import 'package:flutter_test/flutter_test.dart';
import 'package:lab/a.dart';
void main() { testWidgets('t', (t) async { await t.pumpWidget(w()); expect(find.text('x'), findsOneWidget); }); }
EOB
}
for v in a b; do
  [ $v = a ] && R="$BASE" || R="$HEAD"
  RC="$SCR/rc$v"; mkdir -p "$RC"; mk_flutter "$SCR/$v" "$R" "$LOCK"; app "$SCR/$v"
done
for v in a b; do (cd "$SCR/$v" && bazel query 'labels(actual, @h0//:all)' >/dev/null); done
OA=$(ob "$SCR/a"); OB=$(ob "$SCR/b")
ls "$OA/external" | grep -o '.*flutter+' | sort | uniq -c | tee "$OUT/names.txt"
PRE=$(ls "$OA/external" | grep 'flutter+h0$' | sed 's/h0$//')
DPRE=ai_rules_dart++dart+
say "prefixes: $PRE $DPRE"
fetch() { (cd "$SCR/$1" && bazel fetch --repo="@@$2"); }
# warm: everything a repository needs but itself
for v in a b; do fetch $v "${PRE}flutter_assets_tool"; fetch $v "${PRE}flutter_linux-x64"; done
DV=$(cat "$OA/external/${PRE}flutter_linux-x64/dart-sdk/version"); say "bundled Dart: $DV"
MC="${DPRE}dart_module_compiler_$(echo "$DV" | tr .- __)"
cat >"$SCR/reset.sh" <<'E'
#!/usr/bin/env bash
# reset.sh WORKSPACE OUTPUT_BASE REPO keep|drop: forgets one fetched repository, and with drop what it downloaded
set -euo pipefail
(cd "$1" && bazel shutdown)
chmod -R u+w "$2/external/$3" 2>/dev/null || true
rm -rf "$2/external/$3" "$2/external/@$3.marker"
if [ "$4" = drop ]; then for s in $(cat "$1.shas"); do rm -rf "$(cat "$1.rc")/content_addressable/sha256/$s"; done; fi
E
chmod +x "$SCR/reset.sh"; echo "$SCR/rca" >"$SCR/a.rc"; echo "$SCR/rcb" >"$SCR/b.rc"
compare() { # REPO NAME PAIRS
  local repo="$1" name="$2" pairs="$3" v o
  for v in a b; do
    o=$OA; [ $v = b ] && o=$OB
    fetch $v "$repo" >/dev/null 2>&1; : >"$SCR/$v.shas"; "$SCR/reset.sh" "$SCR/$v" "$o" "$repo" keep
    ls "$SCR/rc$v/content_addressable/sha256" >"$SCR/all"
    # the archives of this repository are those a fetch without network access would miss
    rm -rf "$SCR/rcsave"; mv "$SCR/rc$v/content_addressable" "$SCR/rcsave"; mkdir -p "$SCR/rc$v"
    (cd "$SCR/$v" && bazel fetch --repo="@@$repo" >/dev/null 2>&1)
    ls "$SCR/rc$v/content_addressable/sha256" >"$SCR/got"; cp -an "$SCR/rcsave/." "$SCR/rc$v/content_addressable/"
    for s in $(cat "$SCR/got"); do f="$SCR/rc$v/content_addressable/sha256/$s/file"; [ "$(head -c1 "$f" | xxd -p)" = 1f ] || [ "$(head -c2 "$f")" = PK ] || continue; echo "$s"; done >"$SCR/$v.shas" 2>/dev/null
    say "$name, $v: $(wc -l <"$SCR/$v.shas") archives, $(for s in $(cat "$SCR/$v.shas"); do stat -c %s "$SCR/rc$v/content_addressable/sha256/$s/file"; done | awk '{t+=$1} END{printf "%.1f MB", t/1e6}'), $(find "$o/external/$repo" -type f | wc -l) files, $(du -sm "$o/external/$repo" | cut -f1) MB"
  done
  diff -r "$OA/external/$repo" "$OB/external/$repo" >"$OUT/$name.diff" && say "$name: trees byte-identical" || say "$name: trees differ: $(head -5 "$OUT/$name.diff")"
  python3 "$AB" --name "$name cold network" --pairs "$pairs" --warmup 0 \
    --prep-a "$SCR/reset.sh $SCR/a $OA $repo drop" --prep-b "$SCR/reset.sh $SCR/b $OB $repo drop" \
    --a "cd $SCR/a && bazel fetch --repo=@@$repo" --b "cd $SCR/b && bazel fetch --repo=@@$repo"
  python3 "$AB" --name "$name archives cached" --pairs 8 --warmup 0 \
    --prep-a "$SCR/reset.sh $SCR/a $OA $repo keep" --prep-b "$SCR/reset.sh $SCR/b $OB $repo keep" \
    --a "cd $SCR/a && bazel fetch --repo=@@$repo" --b "cd $SCR/b && bazel fetch --repo=@@$repo"
  for v in a b; do (cd "$SCR/$v" && bazel shutdown); done
  for v in a b; do o=$OA; [ $v = b ] && o=$OB; "$SCR/reset.sh" "$SCR/$v" "$o" "$repo" drop; (cd "$SCR/$v" && bazel fetch --repo="@@$repo" --profile="$OUT/${name// /_}-$v.profile.gz" >/dev/null 2>&1); done
}
apart "$SCR/a" "$SCR/b"
compare "${PRE}flutter_assets_tool" "asset tool sources" 10
cp "$SCR/a.shas" "$SCR/asset.shas"
compare "$MC" "module compiler sources" 10
# What a release's user fetches: the table of the last release in both checkouts.
curl -sSfL https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_flutter-v0.51.0/rules_flutter-v0.51.0.tar.gz | tar xz -C "$SCR"
T=$(find "$SCR" -maxdepth 5 -path '*rules_flutter-*/flutter/private/prebuilt_tools.json' | head -1); cp "$T" "$OUT/"
for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"; cp "$T" "$R/rules_flutter/flutter/private/prebuilt_tools.json"; done
FV=$(python3 -c "import json;print(' '.join(json.load(open('$T'))['tools']))"); say "released table: Flutter $FV"
FV=${FV%% *}
for v in a b; do
  cat >>"$SCR/$v/MODULE.bazel" <<EOM
flutter.toolchain(flutter_version = "$FV")
EOM
  o=$OA; [ $v = b ] && o=$OB
  (cd "$SCR/$v" && bazel clean --expunge >/dev/null 2>&1)
  (cd "$SCR/$v" && bazel test //app:t --test_output=errors --profile="$OUT/release-$v.profile.gz" 2>&1 | tail -15)
  ls "$o/external" | grep -v marker >"$OUT/release-$v.repos"
  say "release table, $v: test green; asset tool repositories fetched: $(grep -c 'assets_tool' "$OUT/release-$v.repos" || true) ($(grep 'assets_tool' "$OUT/release-$v.repos" | xargs))"
done

# The same user, one repository: what the prebuilt tool makes Bazel fetch in A and in B.
cat "$OUT/release-a.repos" "$OUT/release-b.repos" | grep assets_tool | grep -v '^@' | sort -u
RA=$(grep 'assets_tool$' "$OUT/release-a.repos" | grep -v '^@' | head -1); RB=$(grep 'assets_tool_runtime$' "$OUT/release-b.repos" | grep -v '^@' | head -1)
[ -n "$RA" ] && [ -n "$RB" ]
! grep -q 'assets_tool$' "$OUT/release-b.repos" || say "B still fetches the full repository"
cp "$SCR/asset.shas" "$SCR/a.shas"; : >"$SCR/b.shas"
for x in "a $OA $RA" "b $OB $RB"; do set -- $x; say "$1: $3: $(find "$2/external/$3" -type f | wc -l) files, $(du -sm "$2/external/$3" | cut -f1) MB"; done
python3 "$AB" --name "asset tool repository of a release's user, cold network" --pairs 10 --warmup 0 \
  --prep-a "$SCR/reset.sh $SCR/a $OA $RA drop" --prep-b "$SCR/reset.sh $SCR/b $OB $RB drop" \
  --a "cd $SCR/a && bazel fetch --repo=@@$RA" --b "cd $SCR/b && bazel fetch --repo=@@$RB"
for v in a b; do (cd "$SCR/$v" && bazel shutdown); done
# The whole first build of that user: is the repository on its critical path?
cat >"$SCR/first.sh" <<'E'
#!/usr/bin/env bash
set -euo pipefail
(cd "$1" && bazel clean --expunge >/dev/null 2>&1)
for s in $(cat "$2"); do rm -rf "$(cat "$1.rc")/content_addressable/sha256/$s"; done
E
chmod +x "$SCR/first.sh"
python3 "$AB" --name "first build and test of a release's user, only the asset tool archives uncached" --pairs 5 --warmup 0 \
  --prep-a "$SCR/first.sh $SCR/a $SCR/asset.shas" --prep-b "$SCR/first.sh $SCR/b $SCR/asset.shas" \
  --a "cd $SCR/a && bazel test //app:t" --b "cd $SCR/b && bazel test //app:t"
for v in a b; do (cd "$SCR/$v" && bazel shutdown); done
# The same tests on both sides, with whole logs: an error that only B has fails the run.
for R in "$BASE" "$HEAD"; do git -C "$R" checkout -q -- rules_flutter/flutter/private/prebuilt_tools.json; done
bad=0
tests() { # MODULE PATTERN FILTER
  local v R; for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"
    (cd "$R/$1" && bazel test --lockfile_mode=off --keep_going $(bazel query --lockfile_mode=off "filter('$3', tests($2))" 2>/dev/null)) >"$OUT/tests-$1-$v.log" 2>&1 && rc=0 || rc=$?
    say "$1 tests, $v: exit $rc; $(grep -E '^Executed' "$OUT/tests-$1-$v.log" | tail -1)"
    grep -E '^ERROR|FAILED|^FAIL' "$OUT/tests-$1-$v.log" | sed "s#$R##g" | sort -u >"$OUT/errors-$1-$v.txt" || true
    head -8 "$OUT/errors-$1-$v.txt" | cut -c1-400 | tee -a "$GITHUB_STEP_SUMMARY"; (cd "$R/$1" && bazel shutdown)
  done
  eval "$1_rc=$rc"; [ "$rc" = 0 ] || bad=1
}
tests rules_flutter //flutter/tests/... 'download|prebuilt|assets_tool|extension|repositor|toolchain|version'
tests rules_dart //dart/tests/... 'module_compiler|download|toolchain|version'
exit $bad
