#!/bin/bash
# job.sh APP ERA TOTAL SKIP ONLY | daily APP ERA SEED COUNT: on a hosted runner, programs in o/: compares the saves of these commits; logs in t/
# without RULE ...: the same careful or daily edits with a rule left out: a fault says that the rule was needed
# careful, then clean (the saves without errors), plain, commit; and what 8f0faf916 compiles for careful and commit
export FLUTTER=$PWD/flutter; mkdir -p t; H=$(dirname $0)
run() { local n=$1 p=$2; shift 2; o/run --new_gen_semi_max_size=32 --old_gen_heap_size=6500 o/$p.aot replay --platform=$FLUTTER/bin/cache/artifacts/engine/common/flutter_patched_sdk/platform_strong.dill $O "$@" > t/$n.txt 2>&1 || echo "$n ended with $?"; }
if [ $1 = without ]; then r=$2; shift 2
  if [ $1 = daily ]; then O=$($H/app.sh $2 $3 app) || { echo "$O"; exit 1; }; run $2-$3-$4-dailyx$r new --daily=$5 --seed=$4 --broken=$r
  else O=$($H/app.sh $1 $2 app) || { echo "$O"; exit 1; }; run $1-$2-$4-carefulx$r new --commits=$3 --skip=$4 --only=$5 --broken=$r; fi
elif [ $1 = daily ]; then O=$($H/app.sh $2 $3 app) || { echo "$O"; exit 1; }; n=$2-$3-$4
  run $n-daily new --daily=$5 --seed=$4; run $n-daily0 old --alone=reload --daily=$5 --seed=$4
else O=$($H/app.sh $1 $2 app) || { echo "$O"; exit 1; }; n=$1-$2-$4; R="--commits=$3 --skip=$4 --only=$5"
  run $n-careful new $R --restarts=9; run $n-clean new $R --errors=t/$n-careful.txt & run $n-commit new $R --order=commit; wait
  run $n-plain new $R --order=plain & run $n-careful0 old $R --alone=reload; run $n-commit0 old $R --alone=reload --order=commit; wait
fi
sed -i -E 's/("error":"[^"]{0,200})[^"]*"/\1"/' t/*.txt; python3 -I $H/rep.py t/*-careful.txt t/*-daily.txt 2>/dev/null | cut -c1-600 || true; wc -l t/*; grep -q '"fault"' t/*.txt && exit 1; exit 0
