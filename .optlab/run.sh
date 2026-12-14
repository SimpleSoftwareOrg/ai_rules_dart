#!/usr/bin/env bash
# Repositories that never enter Bazel's repo contents cache: Maven artifacts of the Android model, pub cycles, the hub index, yaml2json.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
T="$HEAD/.optlab/life.py"; E=rules_flutter/e2e/android_plugins; CC="$SCR/rc"; DC="$SCR/dc"
sdk() { RUNNER_OS=Linux NDK_VERSION=28.2.13676358 PACKAGES="platforms;android-34 platforms;android-35 platforms;android-36 build-tools;36.0.0" ATTEMPT_SECONDS=300 ATTEMPTS=2 bash "$BASE/rules_flutter/.github/actions/android-ndk/install.sh"; }
conf() { # DIR OUTPUT_BASE: Bazel's own default for the contents cache (inside the repository cache), one repository cache for both sides
  printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress --disk_cache=\ncommon --downloader_config=%s\n' "$2" "$CC" "$BASE/rules_flutter/.github/actions/android-ndk/maven-mirror.cfg" >"$1/.bazelrc.user"; }
A="$BASE/$E"; B="$HEAD/$E"; OA="$SCR/ob-a"; OB="$SCR/ob-b"
AN="build --nobuild -c dbg //:app_apk"
wipe() { (cd "$1" && bazel shutdown) >/dev/null 2>&1 || true; chmod -R u+w "$2" 2>/dev/null || true; rm -rf "$2"; }
cat >"$SCR/wipe.sh" <<'P'
(cd "$1" && bazel shutdown) >/dev/null 2>&1 || true; chmod -R u+w "$2" 2>/dev/null || true; rm -rf "$2"; sync
P
size() { du -sm "$1/external" 2>/dev/null | cut -f1; }
fill() { # both caches filled once, then what a new output base does on each side
  local v d o; for v in a b; do [ $v = a ] && { d="$A"; o="$OA"; } || { d="$B"; o="$OB"; }
    conf "$d" "$o"; (cd "$d" && full "fill-$v" bazel $AN); say "$v: repository cache $(du -sm "$CC" | cut -f1) MB, contents cache $(du -sm "$CC/contents" 2>/dev/null | cut -f1) MB"
    wipe "$d" "$o"; echo '{}' >"$SCR/m0"
    (cd "$d" && full "new-$v" bazel $AN --noslim_profile --experimental_profile_include_target_label --profile="$OUT/new-$v.gz"); python3 "$T" marks "$o" "$SCR/m-$v"
    python3 "$T" row "$v: new output base, warm caches" - "$SCR/m0" "$SCR/m-$v" "$OUT/new-$v.gz" | cut -c1-900; say "$v: external/ of the new output base: $(size "$o") MB"
    python3 - "$SCR/m-$v" <<'P'
import collections,json,re,sys
m=json.load(open(sys.argv[1])); c=collections.Counter((re.sub(r"(maven_|dart_pub__|_maven_artifact|\+android_model\+).*",r"\1",k),v[1]) for k,v in m.items())
for (k,l),n in c.most_common(25): print(f"  {n:4d} {'link into the cache' if l else 'own directory'} {k}")
P
  done; apart "$A" "$B"
}
speed() {
  ab --name "e2e/android_plugins, new output base, warm caches, analyse the debug APK" --pairs 8 --warmup 1 --prep-a "bash $SCR/wipe.sh $A $OA" --prep-b "bash $SCR/wipe.sh $B $OB" --a "cd $A && bazel $AN" --b "cd $B && bazel $AN"
}
contents() { # every repository of both sides, followed through its link
  local v o; for v in a b; do [ $v = a ] && o="$OA" || o="$OB"
    (cd "$o/external" && for r in $(ls -d *android_model+* *dart_yaml2json* *flutter_pub_hubs* *pub_scc* 2>/dev/null | grep -v '\.marker$' | grep -v '+android_model$' | sort); do echo "$r $(cd "$r" && find -L . -type f -printf '%m %p\n' -exec sha256sum {} \; | sort | sha256sum)"; done) >"$SCR/c.$v"; done
  say "$(wc -l <"$SCR/c.a") repositories compared"; same "$SCR/c.a" "$SCR/c.b" "repository contents and file modes"
  for v in a b; do [ $v = a ] && o="$A" || o="$B"; (cd "$o" && bazel aquery -c dbg --output=text //:app_apk) 2>"$OUT/aq-$v.log" | sed "s#$SCR/ob-$v#OB#g;s#$GITHUB_WORKSPACE/\(base\|head\)#R#g" >"$SCR/aq.$v"; done; say "action graph: $(grep -c '^action ' "$SCR/aq.a") actions"; same "$SCR/aq.a" "$SCR/aq.b" "action graph"
}
apk() { # the APK of each side; the disk cache shows whether B's actions are A's
  local v d; for v in a b; do [ $v = a ] && d="$A" || d="$B"; (cd "$d" && full "apk-$v" bazel build -c dbg --disk_cache="$DC" //:app_apk); grep -E "processes?:" "$OUT/apk-$v.log" | tail -1
    (cd "$d" && for f in $(bazel cquery -c dbg --output=files //:app_apk 2>/dev/null); do echo "$(basename "$f") $(sha256sum <"$f")"; done) >"$SCR/apk.$v"; done
  cat "$SCR/apk.a"; same "$SCR/apk.a" "$SCR/apk.b" "APK"; (cd "$A" && bazel shutdown); (cd "$B" && bazel shutdown)
}
units() { tests_ab flutter rules_flutter //flutter/tests/... 'scc|hubs|android_model|pub_package'; (cd "$HEAD/rules_flutter/e2e/pub_scc" && last 40 bazel test --lockfile_mode=off //... && bazel shutdown); }
smoke_() { python3 -m py_compile "$T"; sdk; }
SMOKE_LIMIT=400 smoke smoke_
section fill fill
section speed speed fill
section contents contents fill
section units units
section apk apk fill
finish
