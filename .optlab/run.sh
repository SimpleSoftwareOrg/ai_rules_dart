#!/usr/bin/env bash
# Clean-up: B = dead code of the Apple rules removed and two copied helpers merged. Same tests, same action graph.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
cd "$HEAD"
for n in resolve_binary_pod_stub resolve_swiftpm_pod_stub USE_XTOOL_BACKEND IS_XTOOL_EXPLICIT IS_RULES_APPLE_EXPLICIT mhCigam64 fatCigam lcSegment lcSymseg _swiftpm_setting_split_top; do
  say "$n: main $( (cd "$BASE" && git grep -wn "$n" -- rules_flutter rules_dart || true) | wc -l) mentions, here $( (git grep -wn "$n" -- rules_flutter rules_dart || true) | wc -l)"
done
cd rules_flutter
Q='filter("swiftpm|apple|ios|macos|xtool|pods|settings", tests(//flutter/tests:all)) + tests(//tests/swiftpm_model/...) + tests(//flutter/private/apple_model/...) + filter("macho|xtool|plist|codesign|native_exe", tests(//flutter/private/tools:all))'
T=$(bazel query "($Q) except attr(tags, '\bmanual\b', $Q)" 2>/dev/null)
say "$(wc -w <<< "$T") test targets"
ttest --skip_incompatible_explicit_targets -k $T 2>&1 | tee "$OUT/dead-code-test.log" | tail -40
say "$(grep -E '^Executed|FAILED' "$OUT/dead-code-test.log" | tr '\n' ';')"
bazel build "${BZ[@]}" //flutter/private:swiftpm_resources //flutter/private:swiftpm_manifest //flutter/private:swiftpm_settings
IOS="--config=linux_analysis --platforms=@rules_flutter//flutter/platforms:ios_arm64 --ios_multi_cpus=arm64"
P=""; for p in cloud_firestore firebase_auth firebase_core firebase_messaging google_maps_flutter_ios image_picker_ios webview_flutter_wkwebview url_launcher_ios permission_handler_apple; do P="$P + deps(@deps__$p//:${p}_apple_ios)"; done
# one workspace path and one output base path for all, so that only the rules differ; a2 is the control
OQ="$RUNNER_TEMP/oq"
aq() { (cd "$BASE/rules_flutter/e2e/ios_plugin_matrix" && bazel --output_base="$OQ" aquery $IOS --output=text "${P# + }" 2>"$W/$1.err" | sort > "$W/$1.aq") || { tail -20 "$W/$1.err"; exit 1; }; (cd "$BASE/rules_flutter/e2e/ios_plugin_matrix" && bazel --output_base="$OQ" clean --expunge >/dev/null 2>&1); rm -rf "$OQ"; }
aq a1; aq a2; git -C "$HEAD" diff "$(git -C "$BASE" rev-parse HEAD)" HEAD -- rules_flutter | git -C "$BASE" apply; aq b
say "actions of 9 Apple plugins: $(grep -c '^action ' "$W/a1.aq") in A, $(grep -c '^action ' "$W/b.aq") in B"
for x in a2 b; do cmp -s "$W/a1.aq" "$W/$x.aq" && say "a1 against $x: aquery text with action keys identical" || { say "a1 against $x: $(diff "$W/a1.aq" "$W/$x.aq" | grep -c '^>' || true) lines differ"; diff "$W/a1.aq" "$W/$x.aq" > "$W/d" || true; sed -n 1,20p "$W/d" | cut -c1-300; }; done
