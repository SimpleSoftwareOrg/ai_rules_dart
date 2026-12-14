#!/usr/bin/env bash
# E1: what a dart_test costs at analysis. V1: a clean closure's entry is not scanned for having two sources. V2: V1, and a stated
# package keeps the clean closure. Then a survey of a clean build of 1,000 one-file libraries.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
tree v1 63fef4923; tree v2 5ed708901; V="$RUNNER_TEMP/v"
G="--layers 25 --files 20 --tests 200"
ws plainA "$BASE" $G; ws plainB "$V/v1" $G; ws idA "$BASE" $G --identity; ws idB "$V/v2" $G --identity
for n in plainA plainB; do (cd "$WS/$n" && $BZ build --nobuild //...) 2>&1 | tail -3; done
python3 "$AB" --name "E1a analysis, 500 libraries of 20 files, 200 tests with a runner" --pairs 12 --warmup 2 --a "$(analyze plainA)" --b "$(analyze plainB)"
for n in plainA plainB; do prof $n //... 12; fresh_heap $n; done
for n in idA idB; do (cd "$WS/$n" && $BZ build --nobuild //...) 2>&1 | tail -3; done
python3 "$AB" --name "E1b the same, tests state their package" --pairs 12 --warmup 2 --a "$(analyze idA)" --b "$(analyze idB)"
for n in idA idB; do prof $n //... 12; fresh_heap $n; done
# Same outputs: ten tests run in both, every output file compared.
T=$(for t in 0 25 50 75 100 125 150 175 199; do (cd "$WS/idA" && grep -rl "\"t${t}_test\"" --include=BUILD.bazel l*/ | sed "s|/BUILD.bazel|:t${t}_test|;s|^|//|"); done)
for n in idA idB; do (cd "$WS/$n" && $BZ test --disk_cache="$RUNNER_TEMP/dc" $T 2>&1 | tail -14
  find -L bazel-out/*/bin/l* -type f \( -name "*.dill" -o -name "*.package_roots" -o -name "*.package_config.json" -o -name "index.json" \) | sort | xargs sha256sum > "$OUT/$n.sha"
  $BZ aquery --output=jsonproto 'mnemonic("DartKernel", //...)' 2>/dev/null | python3 -c "
import json,sys; d=json.load(sys.stdin); k={x['id']:x for x in d['depSetOfFiles']}
def f(i,s):
    if i in s[1]: return
    s[1].add(i); s[0].update(k[i].get('directArtifactIds',[])); [f(j,s) for j in k[i].get('transitiveDepSetIds',[])]
t={x['id']:x['label'] for x in d['targets']}; n=[]
for a in d['actions']:
    if not t[a['targetId']].endswith('_test'): continue
    s=(set(),set()); [f(i,s) for i in a.get('inputDepSetIds',[])]; n.append(len(s[0]))
print('- inputs of a test entry compile, $n: %s' % sorted(n)[:12])" | tee -a "$GITHUB_STEP_SUMMARY"); done
diff "$OUT/idA.sha" "$OUT/idB.sha" && say "- outputs of the tests identical: $(wc -l < "$OUT/idA.sha") files" || say "- OUTPUTS DIFFER"
for n in idA idB; do (cd "$WS/$n" && $BZ shutdown); done
# Survey
ws surv "$BASE" --layers 50 --bin
(cd "$WS/surv"; $BZ build --disk_cache="$RUNNER_TEMP/dc" //l0/... 2>&1 | tail -2
 $BZ build --profile="$OUT/surv.trace.gz" //bin:kernel 2>&1 | tail -4; say "- heap surv: $(heap surv)"
 say '#### Actions of //bin:kernel'; say '```'; $BZ aquery --output=summary 'deps(//bin:kernel)' 2>/dev/null | sed -n '/Mnemonics/,/^$/p' | tee -a "$GITHUB_STEP_SUMMARY"; say '```'
 say '#### Output bytes by kind, 1,000 one-file libraries'; say '```'
 find -L bazel-out/*/bin/l* bazel-out/*/bin/bin -type f -printf '%s %p\n' | python3 -c "
import sys,re,collections; c=collections.Counter(); n=collections.Counter()
for l in sys.stdin:
    s,p=l.split(' ',1); p=p.strip(); m=re.search(r'\.(klib/\.names|klib|koutline\.raw|koutline|kmod)(/|\.[a-z_.]+\$|\$)',p); k=m.group(0).strip('/') if m else p.rsplit('.',1)[-1]
    c[k]+=int(s); n[k]+=1
for k,v in c.most_common(): print(f'{v/1e6:10.1f} MB {n[k]:8} {k}')" | tee -a "$GITHUB_STEP_SUMMARY"; say '```')
# The covering tests on the head.
cd "$HEAD/rules_dart"; timeout 1000 $BZ test --disk_cache="$RUNNER_TEMP/dc" --keep_going //dart/tests:all > "$OUT/tests.log" 2>&1 || say "- tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"
