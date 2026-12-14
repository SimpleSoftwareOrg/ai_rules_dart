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
# downloads, and for B the extractions, present
$S "$BASE" run "$OA"; $S "$HEAD" run "$OB"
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
list "$OA" > "$W/a.list"
$S "$HEAD" prep "$OB"; $S "$HEAD" run "$OB"; list "$OB" > "$W/b.list"   # a new output base, served from the cache
wc -l "$W/a.list" "$W/b.list"; cmp "$W/a.list" "$W/b.list"; say "pod repositories: $(cut -d' ' -f1 "$W/a.list" | sort -u | wc -l), $(wc -l < "$W/a.list") files and links, the same names, contents and modes in A and B; dangling: $(grep -c DANGLING "$W/a.list" || true)"
for o in "$OA" "$OB"; do say "$(basename "$o"): $(find "$o/external" -maxdepth 1 -name '*apple_model+apple_model__*' -type l | wc -l) of the pod repositories are links into the contents cache"; done
# action keys: the same workspace path and output base path in turn, A, A again in a new output base of the same path, B
F=rules_flutter/flutter/private/apple_model/pod_source.bzl; OQ="$RUNNER_TEMP/oq"; cp "$BASE/$F" "$W/a.bzl"
aq() { (cd "$BASE/$E2E" && bazel --output_base="$OQ" aquery --config=linux_analysis -c dbg --repository_cache="$RC" --output=text 'deps(//:app)' 2>"$W/aq.err" | sort > "$W/$1.aq") || { tail -20 "$W/aq.err"; exit 1; }; say "$1: pod repositories that are links: $(find "$OQ/external" -maxdepth 1 -name '*apple_model+apple_model__*' -type l | wc -l)"; $S "$BASE" prep "$OQ"; }
aq a1; aq a2; cp "$HEAD/$F" "$BASE/$F"; aq b1; aq b2; cp "$W/a.bzl" "$BASE/$F"
for x in "a1 a2" "a1 b1" "a1 b2"; do set -- $x; cmp -s "$W/$1.aq" "$W/$2.aq" && say "aquery of deps(//:app), $1 against $2: $(grep -c '^action ' "$W/$1.aq") actions, text with action keys identical" || { say "aquery $1 against $2: $(diff "$W/$1.aq" "$W/$2.aq" | grep -c '^>' || true) lines differ, $(diff <(grep -v ActionKey: "$W/$1.aq") <(grep -v ActionKey: "$W/$2.aq") | grep -c '^>' || true) of them not action keys"; }; done
python3 "$AB" --name "ios_pods analysis in a new output base, downloads present" --pairs 6 --warmup 0 --prep-a "$S $BASE prep $OA" --a "$S $BASE run $OA" --prep-b "$S $HEAD prep $OB" --b "$S $HEAD run $OB"
# the first fetch: only the walk, over the largest source, five times in one repository rule
F=$(du -s "$OA"/external/*apple_model__github_com_firebase_firebase* | sort -rn | head -1 | cut -f2); say "walked tree: $(find "$F/" -type f | wc -l) files, $(find "$F/" -type d | wc -l) directories"
mkdir -p "$W/walk"; cd "$W/walk"; cp "$HEAD/rules_flutter/.bazelversion" . ; echo 'use_repo_rule("//:walk.bzl", "a")(name = "wa", top = "'"$F"'/src")
use_repo_rule("//:walk.bzl", "b")(name = "wb", top = "'"$F"'/src")' > MODULE.bazel; touch BUILD.bazel
python3 - "$BASE" "$HEAD" > walk.bzl <<'P'
import re, sys
print('_BUILD_FILES = ["BUILD", "BUILD.bazel", "WORKSPACE", "WORKSPACE.bazel", "MODULE.bazel", "REPO.bazel"]')
for s, d in zip("ab", sys.argv[1:]):
    t = open(d + "/rules_flutter/flutter/private/apple_model/pod_source.bzl").read()
    print(re.search(r"def _drop_build_files.*?(?=\ndef )", t, re.S).group(0).replace("_drop_build_files", "_w" + s))
    print("def _i%s(ctx):\n    for _ in range(5):\n        _w%s(ctx, ctx.attr.top)\n    ctx.file('BUILD.bazel', '')\n%s = repository_rule(implementation = _i%s, local = True, attrs = {'top': attr.string()})" % (s, s, s, s))
P
bazel fetch --force --repo=@wa >/dev/null 2>&1 || { bazel fetch --force --repo=@wa; exit 1; }
python3 "$AB" --name "walk of the firebase source x5" --pairs 15 --warmup 2 --a "cd $W/walk && bazel fetch --force --repo=@wa" --b "cd $W/walk && bazel fetch --force --repo=@wb"
ttest //flutter/private/apple_model/tests:all 2>&1 | tail -25
cd "$HEAD/rules_flutter"; R=$(ls "$OB/external" | grep "apple_model+apple_model__" | grep -v '^@' | sed 's/^/@@/' | head -40 | tr '\n' ' ')
bazel run "${BZ[@]}" //tools/repo_contents_cache -- --workspace=e2e/ios_pods --repository_cache="$RC" $R 2>&1 | tail -30
