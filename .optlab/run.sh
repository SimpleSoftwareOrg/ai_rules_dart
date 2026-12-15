#!/usr/bin/env bash
# L5 hash344: #855 (CanvasKit wasmHashes once per toolchain) on the oldest line, Flutter 3.44.8, whose bootstrap has no
# wasmHashes: e2e/oldest_line's release web app (dart2js) built by main (A) and by main + #855's prototype (B, .optlab/855.patch):
# bundles byte for byte, B's extra action, and the bundle step after a web/ edit (A/B, alternating).
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=300
. "$L/sections.sh"
say() { tee -a "$S"; }
bz() { local s="$1"; shift; (cd "$T/w$s" && bazel --output_base="$T/ob-$s" "$@"); }
check() {
  python3 -m py_compile "$L/ol_ws.py" "$L/webcmp.py" "$L/logs.py"
  rm -rf "$T/b"; cp -a "$BASE" "$T/b"; patch -p1 -s -d "$T/b" < "$L/855.patch"
  python3 "$L/ol_ws.py" "$T/wa" "$BASE"; python3 "$L/ol_ws.py" "$T/wb" "$T/b"
  last 2 bz a build --nobuild -c opt //:web; last 2 bz b build --nobuild -c opt //:web
}
build() {
  local s t out
  for s in a b; do
    t=$SECONDS; last 3 bz $s build -c opt --profile="$O/first-$s.json.gz" //:web; echo "first -c opt //:web ($s): $((SECONDS - t)) s" | say
    python3 "$L/logs.py" "$s: first build" "$O/first-$s.json.gz" | grep -E "^\| (Flutter|mnemonic)" | head -12
    out=$(bz $s cquery -c opt --output=files //:web 2> /dev/null | grep "_web$" | head -1); rm -rf "$T/out-$s"; cp -rL "$T/w$s/$out" "$T/out-$s"
  done
  python3 "$L/webcmp.py" "3.44.8 oldest_line //:web: main (A) against main + #855 (B)" "$T/out-a" "$T/out-b" | say
  diff -r "$T/out-a" "$T/out-b" > /dev/null && echo "bundles A and B: identical, every file" | say || echo "bundles A and B DIFFER" | say
  grep -c wasmHashes "$T/out-a/flutter_bootstrap.js" || echo "no wasmHashes in A's flutter_bootstrap.js" | say
}
edit() { python3 - "$T/w$1/web/manifest.json" "$2" <<'Q'
import re, sys
p, n = sys.argv[1:3]; s = open(p).read(); t = re.sub(r'"description": "[^"]*"', f'"description": "lab {n}"', s, count=1); assert t != s; open(p, "w").write(t)
Q
}
export -f edit bz
timing() {
  python3 "$L/ab.py" --name "3.44.8 release web, web/manifest.json edit -> bundle: main (A) vs #855 (B)" --pairs 8 --warmup 1 \
    --prep-a "edit a \$RANDOM" --a "bz a build -c opt //:web" --prep-b "edit b \$RANDOM" --b "bz b build -c opt //:web"
  bz b build -c opt --profile="$O/edit-b.json.gz" //:web > /dev/null 2>&1 || true
}
smoke check
section build build
section timing timing build
bz a shutdown || true; bz b shutdown || true
finish
