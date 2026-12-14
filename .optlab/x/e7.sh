# E7: a dart_library without a build hook has no edge to the ten platform constraints, the Android API flag and (a named one) the link tool.
. "$LAB/lib.sh"
G="--layers 150"
ws impA "$BASE" $G; ws impB "$HEAD" $G
for n in impA impB; do (cd "$WS/$n" && $BZ build --nobuild //... 2>&1 | tail -4); done
python3 "$AB" --name "E7 analysis, 3,000 libraries of one file" --pairs 15 --warmup 2 --a "$(analyze impA)" --b "$(analyze impB)"
for i in 1 2 3; do fresh_heap impA; fresh_heap impB; done
for n in impA impB; do (cd "$WS/$n"; $BZ build --nobuild //... >/dev/null 2>&1; say "- deps of one library, $n: $($BZ cquery --implicit_deps 'deps(//l0/p0_0, 1)' 2>/dev/null | wc -l)"; $BZ shutdown); done
