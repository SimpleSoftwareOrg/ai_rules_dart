#!/usr/bin/env bash
# L18: an edit of one Objective-C file of a plugin (e2e/ios_path_plugin, path_greeter's RdfObjcGreeting.m, 7 lines)
# takes 3-4 s in ObjcCompile. Is it the sandbox (no shared Clang module cache)? A: as is; B: --strategy=ObjcCompile=local.
set -uo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" WS="$HEAD/rules_flutter/e2e/ios_path_plugin"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
export M="$WS/plugins/path_greeter/ios/path_greeter/Sources/path_greeter/RdfObjcGreeting.m"
export BZ="bazel build --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no -c dbg --ios_multi_cpus=sim_arm64 //:app"
cat > "$RUNNER_TEMP/edit_m.py" <<'P'
import re, sys
p = sys.argv[1]; t = open(p).read(); n = int(open(p + ".n").read()) + 1 if __import__("os").path.exists(p + ".n") else 1
t2 = re.sub(r'@"objc says v[0-9]+"', '@"objc says v%d"' % (n + 1), t); assert t2 != t; open(p, "w").write(t2); open(p + ".n", "w").write(str(n))
P
smoke_fn() { python3 "$RUNNER_TEMP/edit_m.py" "$M"; grep -n "objc says" "$M"; }
prep() {
  local t0; cd "$WS"; t0=$(now)
  $BZ > "$OUT/clean.log" 2>&1 || { tail -80 "$OUT/clean.log"; return 1; }
  say "clean: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/clean.log" | tr '\n' ' ')"
  bazel aquery --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 -c dbg --ios_multi_cpus=sim_arm64 'mnemonic("ObjcCompile", deps(//:app))' --output=text 2> /dev/null > "$OUT/aquery.txt" || true
  python3 - "$OUT/aquery.txt" <<'P'
import re, sys
t = open(sys.argv[1]).read(); acts = t.split("\naction ")
print("ObjcCompile actions:", len(acts) - 1)
for a in acts:
    if "RdfObjcGreeting.m" in a:
        args = re.findall(r"(-fmodule[^ ]*|-fmodules[^ ]*|-fimplicit[^ ]*|-fno-implicit[^ ]*|-gmodules|-fmodule-map-file=[^ ]*|-fmodule-name=[^ ]*|-fmodules-cache-path=[^ ]*)", a)
        print("RdfObjcGreeting.m module flags:", " ".join(sorted(set(args))))
        m = re.search(r"Command Line: \((.*?)\)\n", a, re.S); print((m.group(1) if m else a)[:3000])
P
  for i in 1 2; do
    python3 "$RUNNER_TEMP/edit_m.py" "$M"; t0=$(now); $BZ --profile="$OUT/edit-a$i.json.gz" > "$OUT/edit-a$i.log" 2>&1
    say "edit (sandboxed) $i: $(since $t0) s; $(grep -E 'processes?:' "$OUT/edit-a$i.log")"
    python3 "$L/prof.py" "$OUT/edit-a$i.json.gz" "edit-a$i" 8 | head -14
    python3 "$RUNNER_TEMP/edit_m.py" "$M"; t0=$(now); $BZ --strategy=ObjcCompile=local --profile="$OUT/edit-b$i.json.gz" > "$OUT/edit-b$i.log" 2>&1
    say "edit (ObjcCompile local) $i: $(since $t0) s; $(grep -E 'processes?:' "$OUT/edit-b$i.log")"
    python3 "$L/prof.py" "$OUT/edit-b$i.json.gz" "edit-b$i" 8 | head -14
  done
}
ab() {
  cd "$WS"
  python3 "$AB" --name "objc-edit-sandbox-vs-local" --pairs 12 --warmup 1 \
    --prep-a "python3 $RUNNER_TEMP/edit_m.py $M" --prep-b "python3 $RUNNER_TEMP/edit_m.py $M" \
    --a "$BZ" --b "$BZ --strategy=ObjcCompile=local"
}
clean_ab() { # clean builds of three Objective-C pods of e2e/ios_pods (GoogleUtilities, Google-Maps-iOS-Utils, permission_handler_apple)
  local P="$HEAD/rules_flutter/e2e/ios_pods" C t0
  C="bazel build --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no -c dbg --platforms=@apple_support//platforms:ios_sim_arm64 --ios_minimum_os=15.0 @apple_model//:GoogleUtilities @apple_model//:Google-Maps-iOS-Utils @apple_model//:permission_handler_apple"
  cd "$P"; t0=$(now); $C > "$OUT/pods-first.log" 2>&1 || { tail -60 "$OUT/pods-first.log"; return 1; }
  say "pods first (fetch + build): $(since $t0) s; $(grep -E 'processes?:' "$OUT/pods-first.log")"
  bazel clean > /dev/null 2>&1; t0=$(now); $C --profile="$OUT/pods-a.json.gz" > "$OUT/pods-a.log" 2>&1; say "pods clean sandboxed: $(since $t0) s; $(grep -E 'processes?:' "$OUT/pods-a.log")"
  python3 "$L/prof.py" "$OUT/pods-a.json.gz" pods-a 5 | head -4
  bazel clean > /dev/null 2>&1; t0=$(now); $C --strategy=ObjcCompile=local --profile="$OUT/pods-b.json.gz" > "$OUT/pods-b.log" 2>&1; say "pods clean ObjcCompile local: $(since $t0) s; $(grep -E 'processes?:' "$OUT/pods-b.log")"
  python3 "$L/prof.py" "$OUT/pods-b.json.gz" pods-b 5 | head -4
  python3 "$AB" --name "objc-pods-clean-sandbox-vs-local" --pairs 5 --warmup 0 --prep-a "bazel clean" --prep-b "bazel clean" --a "$C" --b "$C --strategy=ObjcCompile=local"
}
smoke smoke_fn
section clean_ab clean_ab
finish
