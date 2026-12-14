#!/usr/bin/env bash
# Clean-up: B = dead code of the Apple rules removed and two copied helpers merged. Same tests, same action graph.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
cd "$HEAD"
for n in resolve_binary_pod_stub resolve_swiftpm_pod_stub USE_XTOOL_BACKEND IS_XTOOL_EXPLICIT IS_RULES_APPLE_EXPLICIT mhCigam64 fatCigam lcSegment lcSymseg _swiftpm_setting_split_top; do
  say "$n: main $( (cd "$BASE" && git grep -wn "$n" -- rules_flutter rules_dart || true) | wc -l) mentions, here $( (git grep -wn "$n" -- rules_flutter rules_dart || true) | wc -l)"
done
cd rules_flutter
T=$(bazel query 'filter("swiftpm|apple|ios|macos|xtool|pods|settings", tests(//flutter/tests:all)) + tests(//tests/swiftpm_model/...) + tests(//flutter/private/apple_model/...) + filter("macho|xtool|plist|codesign|native_exe", tests(//flutter/private/tools:all))' 2>/dev/null)
say "$(wc -w <<< "$T") test targets"
ttest -k $T 2>&1 | tee "$OUT/test.log" | tail -40
say "$(grep -E '^Executed|FAILED' "$OUT/test.log" | tr '\n' ';')"
bazel build "${BZ[@]}" //flutter/private:swiftpm_resources //flutter/private:swiftpm_manifest //flutter/private:swiftpm_settings
IOS="--config=linux_analysis --platforms=@rules_flutter//flutter/platforms:ios_arm64 --ios_multi_cpus=arm64"
P=""; for p in cloud_firestore firebase_auth firebase_core firebase_messaging google_maps_flutter_ios image_picker_ios webview_flutter_wkwebview url_launcher_ios permission_handler_apple; do P="$P + deps(@deps__$p//:${p}_apple_ios)"; done
for x in "$BASE a" "$HEAD b"; do set -- $x; (cd "$1/rules_flutter/e2e/ios_plugin_matrix" && bazel --output_base="$RUNNER_TEMP/o$2" aquery $IOS --output=text "${P# + }" 2>"$W/$2.err" | sort > "$W/$2.aq") || { tail -20 "$W/$2.err"; exit 1; }; done
say "actions of 9 Apple plugins: $(grep -c '^action ' "$W/a.aq") in A, $(grep -c '^action ' "$W/b.aq") in B"
cmp "$W/a.aq" "$W/b.aq" && say "aquery text identical" || { diff "$W/a.aq" "$W/b.aq" | head -40; exit 1; }
