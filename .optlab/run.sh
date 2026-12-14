#!/usr/bin/env bash
# E2b: linked binaries without the libraries' own import checks, when the sources themselves change (a branch switch).
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
ws lkA "$BASE" --layers 25 --bin; ws lkB "$HEAD" --layers 25 --bin
for n in lkA lkB; do (cd "$WS/$n"; $BZ build //bin:kernel 2>&1 | tail -2); done
touchall() { echo "for f in $WS/$1/l*/*/lib/x.dart; do echo \"// \$RANDOM\$RANDOM\" >> \$f; done"; }
python3 "$AB" --name "E2b 500 libraries edited, bin kernel" --pairs 10 --warmup 2 --prep-a "$(touchall lkA)" --prep-b "$(touchall lkB)" --a "cd $WS/lkA && $BZ build //bin:kernel" --b "cd $WS/lkB && $BZ build //bin:kernel"
for i in 1 2 3; do for n in lkA lkB; do bash -c "$(touchall $n)"; cpu "E2b 500 libraries edited, $n" "cd $WS/$n && $BZ build //bin:kernel"; done; done
for n in lkA lkB; do (cd "$WS/$n" && $BZ shutdown); done
