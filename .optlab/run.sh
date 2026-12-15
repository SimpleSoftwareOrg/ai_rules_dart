#!/usr/bin/env bash
# C11: the front end given only the outlines of the request (v-subset) against all it ever loaded (v-uris), in one worker that compiles half of a 2,400-library graph from cold.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"
R() { python3 "$HEAD/.optlab/replay.py" --worker="$T/worker.json" --cwd="$(cat "$T/xr")" --frames="$T/frames" --out="$OUT" "$@"; }
tool() { # VARIANT REF
  local r="$T/r-$1" root f; git -C "$HEAD" worktree add --detach "$r" "$2" > /dev/null
  gen "$T/t-$1" "$r" --libraries=20 > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }
  cd "$T/t-$1"; bz build --disk_cache="$T/dc" //tests:all || return 1
  root=$(bazel info execution_root 2>/dev/null); f=$(find "$root/bazel-out" -name '*module_compiler*.aot' | head -1); [ -n "$f" ] || { echo "no module compiler below $root"; return 1; }
  cp -L "$f" "$T/bin/$1.aot"; chmod u+w "$T/bin/"*; bazel shutdown
}
tools() { mkdir -p "$T/bin" "$T/frames"; tool uris origin/optlab/L3/v-uris; tool subset origin/optlab/L3/v-subset; ls -la "$T/bin"; }
record() {
  git -C "$HEAD" worktree add --detach "$T/r-rec" origin/optlab/L3/recorder > /dev/null
  gen "$T/g" "$T/r-rec" --libraries=2400 --lines=600000 > "$OUT/logs/gen-g.log" 2>&1 || { tail -50 "$OUT/logs/gen-g.log"; return 1; }
  cd "$T/g"; bz build --disk_cache="$T/dc" //tests:all --worker_extra_flag=DartKernel=--worker-timing "--worker_extra_flag=DartKernel=--record-frames=$T/frames"; ls "$T/frames" | wc -l
  python3 - "$(pgrep -f 'module_compiler.*aot.*--persistent_worker' | head -1)" "$T/worker.json" <<'PY'
import json, sys
json.dump({"argv": [x for x in open(f"/proc/{sys.argv[1]}/cmdline").read().split("\0") if x and not x.startswith("--record-frames")]}, open(sys.argv[2], "w"))
PY
  bazel info execution_root 2>/dev/null > "$T/xr"; bazel shutdown; chmod -R u+w "$(cat "$T/xr")/bazel-out"; df -h "$T" | tail -1; free -m | sed -n 2p
}
one() { R --tool "uris=$T/bin/uris.aot" --tool "subset=$T/bin/subset.aot" --name one2400 --sizes=1 --every=2 --rounds=5 --extra=--worker-timing poolv; }
phase() {
  python3 - "$OUT" <<'PY' | tee -a "$SUM"
import glob, re, sys, collections
for v in ("uris", "subset"):
    S = collections.Counter(); n = 0
    for f in glob.glob(f"{sys.argv[1]}/one2400-{v}-*.log"):
        for l in open(f, errors="replace"):
            if ": timing" in l:
                n += 1
                for k, t in re.findall(r" (\w+)=(\d+)ms", l.split(" reason=")[0]): S[k] += int(t)
    print(f"one2400 {v}: {n} requests, ms:", dict(S.most_common()))
PY
}
same() { cd "$(cat "$T/xr")"; (find bazel-out -type f \( -path '*.kmod*' -o -path '*.koutline*' -o -path '*digests*' -o -name '*unused*' -o -name '*excluded*' \) | sort | xargs -d '\n' sha256sum) > "$T/ref"; wc -l < "$T/ref"; }
again() { # every request once more by four subset workers from cold: still what Bazel's build has
  cd "$GITHUB_WORKSPACE"; R --tool "subset=$T/bin/subset.aot" --name again --sizes=4 --rounds=1 poolv > /dev/null; cd "$(cat "$T/xr")"
  cut -c67- "$T/ref" | xargs -d '\n' sha256sum | cmp - "$T/ref" && echo "subset, whole graph by four workers: $(wc -l < "$T/ref") files as Bazel's build has them" | tee -a "$SUM"
}
checks() { cd "$T/r-subset/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test; }
cold() { # the whole graph, as a first build hands it to four workers; and what the last variant left is what Bazel's build has
  R --tool "nine=$T/bin/nine.aot" --tool "subset=$T/bin/subset.aot" --name cold2400 --sizes=4 --rounds=4 poolv; cd "$(cat "$T/xr")"
  cut -c67- "$T/ref" | xargs -d '\n' sha256sum | cmp - "$T/ref" && echo "cold, subset last: $(wc -l < "$T/ref") files as Bazel's build has them" | tee -a "$SUM"
}
smoke tools
section record record
section same same record
section one one record
section phase phase one
section again again same
section tests checks
cp "$OUT"/*2400*.log "$OUT/logs/" 2>/dev/null || true; rm -f "${OUT:?}"/*2400*.log "${OUT:?}"/again-*.log
finish
