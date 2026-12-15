#!/usr/bin/env bash
# rules_flutter's version of #790: which .bzl edits make Bazel fetch which repositories again (host SDK, packages, SDK packages,
# Maven), and what moving the host artifact rules and the hub's package finder into leaf files saves.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
T="$HEAD/.optlab/life.py"; K="$HEAD/.optlab/kinds.py"; E=rules_flutter/e2e/android_plugins
RA="$SCR/ra"; RB="$SCR/rb"; WA="$RA/$E"; WB="$RB/$E"; OA="$SCR/ob-a"; OB="$SCR/ob-b"; CC="$SCR/rc"
AN="build --nobuild -c dbg //:app_apk"
sdk() { RUNNER_OS=Linux NDK_VERSION=28.2.13676358 PACKAGES="platforms;android-34 platforms;android-35 platforms;android-36 build-tools;36.0.0" ATTEMPT_SECONDS=300 ATTEMPTS=2 bash "$BASE/rules_flutter/.github/actions/android-ndk/install.sh"; }
conf() { # WORKSPACE OUTPUT_BASE: one download cache for both sides; no contents cache, so every refetch is a real one and the disk does not fill
  printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --repo_contents_cache=\ncommon --noshow_progress --disk_cache=\ncommon --downloader_config=%s\n' "$2" "$CC" "$BASE/rules_flutter/.github/actions/android-ndk/maven-mirror.cfg" >"$1/.bazelrc.user"; }
cat >"$SCR/salt.sh" <<'P'
echo "# lab $RANDOM$RANDOM" >>"$1"
P

pre() {
  python3 -m py_compile "$T" "$K" "$HEAD/.optlab/closure.py"
  # the static model: how many .bzl files each repository rule's file loads, on main and on this branch
  local v R x
  for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"
    x=""; if [ $v = b ]; then x=rules_flutter/flutter/private/engine_artifacts_repo.bzl; fi
    say "$v: $(python3 "$HEAD/.optlab/closure.py" "$R" rules_flutter/flutter/repositories.bzl rules_flutter/flutter/private/flutter_pub_package.bzl rules_flutter/flutter/private/flutter_pub_scc_spoke.bzl rules_flutter/flutter/private/flutter_sdk_package.bzl rules_flutter/flutter/private/android_model/extension.bzl $x | sed 's/, external.*//' | tr '\n' ';')"
  done
  sdk
}
fill() { # both trees copied (edits go there), both caches warm, both servers up
  local v R W O; mkdir -p "$RA" "$RB"; cp -r "$BASE/rules_dart" "$BASE/rules_flutter" "$RA/"; cp -r "$HEAD/rules_dart" "$HEAD/rules_flutter" "$RB/"
  for v in a b; do [ $v = a ] && { W="$WA"; O="$OA"; } || { W="$WB"; O="$OB"; }
    conf "$W" "$O"; (cd "$W" && full "fill-$v" bazel $AN); done
  apart "$WA" "$WB"; say "download cache $(du -sm "$CC" | cut -f1) MB; external/ $(du -sm "$OA/external" | cut -f1) | $(du -sm "$OB/external" | cut -f1) MB"
  ls "$OA/external" | grep -v marker | sed 's/.*+//' | sort | uniq -c | sort -rn | head -5 || true
}
ev() { # SIDE FILE: one line added to FILE of that side's rules, then the analysis; a row of which repositories came again
  local v="$1" f="$2" R W O t0 s; [ $v = a ] && { R="$RA"; W="$WA"; O="$OA"; } || { R="$RB"; W="$WB"; O="$OB"; }
  s="$v-$(printf '%s' "$f" | tr -cs 'A-Za-z0-9' '_')"
  python3 "$T" marks "$O" "$SCR/m0"; bash "$SCR/salt.sh" "$R/$f"; t0=$(date +%s%N)
  (cd "$W" && full "ev-$s" bazel $AN)
  python3 "$T" marks "$O" "$SCR/m1"; python3 "$K" "$v: $f" "$(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')")" "$SCR/m0" "$SCR/m1" | tee -a "$OUT/matrix.md"
}
matrix() {
  local f; printf '| side: edited file | seconds | repositories fetched again | which |\n|---|---|---|---|\n' >"$OUT/matrix.md"
  for f in rules_flutter/flutter/private/versions.bzl rules_flutter/flutter/private/chrome_headless_shell_repo.bzl rules_flutter/flutter/private/sdk_lines.bzl \
    rules_flutter/flutter/private/flutter_pub_lock_hub.bzl rules_dart/dart/pub/private/pub_plan.bzl rules_flutter/flutter/private/podspec_read.bzl \
    rules_flutter/flutter/private/swiftpm_resolved.bzl rules_flutter/flutter/private/flutter_pub_apple_pods_hub.bzl rules_flutter/flutter/private/flutter_sdk_package.bzl \
    rules_flutter/flutter/private/android_model/maven.bzl rules_dart/dart/private/versions.bzl rules_flutter/flutter/extensions.bzl rules_flutter/flutter/private/flutter_test.bzl \
    rules_flutter/flutter/private/download.bzl; do
    ev a "$f"; ev b "$f"; done
  cat "$OUT/matrix.md" >>"$GITHUB_STEP_SUMMARY"
}
timing() {
  local f n; for f in "rules_flutter/flutter/private/versions.bzl 12" "rules_flutter/flutter/private/flutter_pub_lock_hub.bzl 12"; do
    n="${f#* }"; f="${f% *}"
    ab --name "android_plugins (104 packages): one line added to $f, then analysis of the debug APK" --pairs "$n" --warmup 1 \
      --prep-a "bash $SCR/salt.sh $RA/$f" --prep-b "bash $SCR/salt.sh $RB/$f" --a "cd $WA && bazel $AN" --b "cd $WB && bazel $AN"
  done
  (cd "$WA" && bazel shutdown); (cd "$WB" && bazel shutdown)
}
compare() { # both sides from the same paths, one after the other: every repository's files, and the action graph of the APK
  local v R d="$SCR/same" o="$SCR/ob-same"; for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"
    rm -rf "$d"; mkdir -p "$d"; cp -r "$R/rules_dart" "$R/rules_flutter" "$d/"; conf "$d/$E" "$o"
    (cd "$d/$E" && full "same-$v" bazel $AN); (cd "$d/$E" && bazel aquery -c dbg --output=text //:app_apk 2>"$OUT/aq-$v.log") >"$SCR/aq.$v"
    (cd "$o/external" && for r in $(ls | grep -v '\.marker$' | grep -E 'ai_rules_(flutter|dart)\+\+'); do echo "$r $(find -L "$r" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)"; done) >"$SCR/sum.$v"
    (cd "$d/$E" && bazel shutdown); chmod -R u+w "$o" 2>/dev/null || true; rm -rf "$o"; done
  say "$(wc -l <"$SCR/sum.a") repositories of rules_dart and rules_flutter, $(grep -c '^action ' "$SCR/aq.a") actions"
  same "$SCR/sum.a" "$SCR/sum.b" "repository contents"; same "$SCR/aq.a" "$SCR/aq.b" "action graph of //:app_apk"
}
units() {
  tests_ab flutter rules_flutter "//flutter/tests/... + //docs/..." 'repositor|engine|hub|apple_deps|apple_pods|local_sdk|toolchain|version|doc|sdk_source|bzl'
}
SMOKE_LIMIT=420 smoke pre
section fill fill
# matrix, compare, units: green in 49432696768 on the same tree
# section matrix matrix fill
section timing timing fill
# section compare compare
# section units units
finish
