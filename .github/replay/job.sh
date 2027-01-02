#!/bin/bash
# job.sh APP ERA TOTAL SKIP ONLY | daily APP ERA SEED COUNT: on a hosted runner, programs in o/: compares the saves of these commits; logs in t/
# without RULE ...: the same careful or daily edits with a rule left out: a fault says that the rule was needed
# careful, then clean (the saves without errors), plain, commit; and what 8f0faf916 compiles for careful and commit
export FLUTTER=$PWD/flutter; mkdir -p t; H=$(dirname $0)
# ninja needs 9 GB when both compile: one at a time there, and no restarts
M=6500 W=; case " $* " in *" ninja "*) M=13500 W=wait;; esac
run() { local n=$1 p=$2; shift 2; o/run --new_gen_semi_max_size=32 --old_gen_heap_size=$M o/$p.aot replay --platform=$FLUTTER/bin/cache/artifacts/engine/common/flutter_patched_sdk/platform_strong.dill $O "$@" > t/$n.txt 2>&1 || echo "$n ended with $?"; }
S="o/run --new_gen_semi_max_size=32 o/new.aot"; L=--platform=o/platform.dill
if [ $1 = cases ]; then $S cases $L | tail -60 | tee t/cases.log; exit ${PIPESTATUS[0]}
elif [ $1 = real ]; then tar xzf o/packages.tgz
  for s in $(seq $2 $(($2 + $3 - 1))); do for p in builders state data markup assets; do echo $p $s; done; done | xargs -P 4 -L1 sh -c "$S real $L --packages=packages --edits=120 --program=\$0 --seed=\$1 > t/real-\$0-\$1.log 2>&1"; r=$?
  for f in t/real-*.log; do tail -n 1 $f | grep -q '^{' || { echo "ENDED BADLY $f"; tail -5 $f | cut -c1-300; }; done; grep -hE '^FAULT|^fault' -A 15 t/real-*.log | cut -c1-400 | head -80; exit $r
elif [ $1 = without ]; then r=$2; shift 2
  if [ $1 = daily ]; then O=$($H/app.sh $2 $3 app) || { echo "$O"; exit 1; }; run $2-$3-$4-dailyx$r new --daily=$5 --seed=$4 --broken=$r
  else O=$($H/app.sh $1 $2 app) || { echo "$O"; exit 1; }; run $1-$2-$4-carefulx$r new --commits=$3 --skip=$4 --only=$5 --broken=$r; fi
elif [ $1 = daily ]; then O=$($H/app.sh $2 $3 app) || { echo "$O"; exit 1; }; n=$2-$3-$4
  run $n-daily new --daily=$5 --seed=$4; run $n-daily0 old --alone=reload --daily=$5 --seed=$4
else O=$($H/app.sh $1 $2 app) || { echo "$O"; exit 1; }; n=$1-$2-$4; R="--commits=$3 --skip=$4 --only=$5"
  run $n-careful new $R $([ $W ] || echo --restarts=9); run $n-clean new $R --errors=t/$n-careful.txt & $W; run $n-commit new $R --order=commit; wait
  run $n-plain new $R --order=plain & $W; run $n-careful0 old $R --alone=reload; run $n-commit0 old $R --alone=reload --order=commit; wait
fi
python3 -I $H/rep.py t/*-careful.txt t/*-daily.txt 2>/dev/null | cut -c1-600 || true; wc -l t/*; grep -q '"fault"' t/*.txt && exit 1; exit 0
