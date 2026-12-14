#!/usr/bin/env bash
# A = main, B = pod_source declares itself reproducible and asks for realpath only where it matters.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
E2E=rules_flutter/e2e/ios_pods; RC="$RUNNER_TEMP/rc"
cat > "$W/an.sh" <<S
cd "\$1/$E2E"
if [[ \$2 == prep ]]; then bazel --output_base="\$3" clean --expunge >/dev/null 2>&1; rm -rf "\$3"
else bazel --output_base="\$3" build --nobuild --config=linux_analysis -c dbg --repository_cache="$RC" //:app > "\$3.log" 2>&1 || { tail -40 "\$3.log"; exit 1; }; fi
S
S="bash $W/an.sh"; OA="$RUNNER_TEMP/oa"; OB="$RUNNER_TEMP/ob"
list() { # OUTPUT_BASE: every file of the pod repositories with what it resolves to
  python3 -I - "$1/external" <<'P'
import hashlib, os, sys
root = sys.argv[1]; n = 0
for r in sorted(os.listdir(root)):
    if "apple_model+apple_model__" not in r or r.startswith("@"): continue
    top = os.path.realpath(os.path.join(root, r))
    for d, ds, fs in os.walk(top):
        ds.sort()
        for f in sorted(fs) + [x for x in ds if os.path.islink(os.path.join(d, x))]:
            p = os.path.join(d, f); q = os.path.realpath(p); n += 1
            if os.path.isdir(q): print(r, os.path.relpath(p, top), "->", os.path.relpath(q, top))
            elif not os.path.exists(q): print(r, os.path.relpath(p, top), "DANGLING")
            else: print(r, os.path.relpath(p, top), os.access(q, os.X_OK), hashlib.sha256(open(q, "rb").read()).hexdigest())
P
}
# A alone; B fetched in one output base, which is then deleted, and used from another one at another path
$S "$BASE" run "$OA"; list "$OA" > "$W/a.list"; $S "$BASE" prep "$OA"
$S "$HEAD" run "$RUNNER_TEMP/first"; $S "$HEAD" prep "$RUNNER_TEMP/first"; [[ ! -e "$RUNNER_TEMP/first" ]]
$S "$HEAD" run "$OB"; list "$OB" > "$W/b.list"
say "in $OB: $(find "$OB/external" -maxdepth 1 -name '*apple_model+apple_model__*' -type l | wc -l) pod repositories are links into the contents cache; files and links $(wc -l < "$W/a.list") in A, $(wc -l < "$W/b.list") in B, dangling $(grep -c DANGLING "$W/b.list" || true)"
n=0; for r in "$OB"/external/*apple_model+apple_model__*; do n=$((n + $(find -L "$r" -maxdepth 0 -exec realpath {} \; | xargs -I{} find {} -type l -lname '/*' | tee -a "$OUT/absolute-links.txt" | wc -l))); done; say "absolute links inside the cached repositories: $n"
sed -n 1,3p "$OUT/absolute-links.txt" | xargs -r ls -la
cmp "$W/a.list" "$W/b.list" && say "names, contents and modes equal after the first output base is gone"
