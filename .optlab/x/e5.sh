# E5: DartKernelInfo.owned and .edges hold one entry per library (Label, tuple of Files) in place of one pair of strings per source and edge.
. "$LAB/lib.sh"
G="--layers 50 --files 60"
ws ownA "$BASE" $G; ws ownB "$HEAD" $G
for n in ownA ownB; do (cd "$WS/$n" && $BZ build --nobuild //... 2>&1 | tail -2); done
python3 "$AB" --name "E5 analysis, 1,000 libraries of 60 files" --pairs 10 --warmup 2 --a "$(analyze ownA)" --b "$(analyze ownB)"
for i in 1 2 3; do fresh_heap ownA; fresh_heap ownB; done
for n in ownA ownB; do prof $n //... 14; (cd "$WS/$n"; $BZ shutdown); done
