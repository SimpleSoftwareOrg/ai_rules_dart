#!/usr/bin/env bash
# C6: the carriers scan (which module directories bring a module) at 2,400 libraries: recorded worker requests replayed into one warm worker, the nine patches against the same with the scan.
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
tools() { mkdir -p "$T/bin" "$T/frames"; tool nine origin/optlab/L3/all9; tool carriers origin/optlab/L3/v-carriers; tool uris origin/optlab/L3/v-uris; tool subset origin/optlab/L3/v-subset; ls -la "$T/bin"; }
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
V="--tool nine=$T/bin/nine.aot --tool carriers=$T/bin/carriers.aot --tool uris=$T/bin/uris.aot --tool subset=$T/bin/subset.aot"
all() { R $V --name warm2400 --every=12 --rounds=10 --extra=--worker-timing pass; }
deep() { R $V --name deep2400 --match='^//l1[01][0-9]/' --every=12 --rounds=12 --extra=--worker-timing pass; }
same() { # every variant writes what Bazel's build holds, over the requests of every twelfth module
  local v bad=0; cd "$(cat "$T/xr")"; (find bazel-out -type f \( -path '*.kmod*' -o -path '*.koutline*' -o -path '*digests*' -o -name '*unused*' -o -name '*excluded*' \) | sort | xargs -d '\n' sha256sum) > "$T/ref"; wc -l < "$T/ref"
  for v in carriers uris subset; do touch "$T/marker"; sleep 1.1; (cd "$GITHUB_WORKSPACE"; R --tool "$v=$T/bin/$v.aot" --name "same-$v" --warm=0 --rounds=1 --every=12 pass > /dev/null)
    echo "$v: $(find bazel-out -type f -newer "$T/marker" | wc -l) files written"; cut -c67- "$T/ref" | xargs -d '\n' sha256sum > "$T/now"
    if cmp -s "$T/ref" "$T/now"; then echo "$v: $(wc -l < "$T/ref") files as Bazel's build has them" | tee -a "$SUM"; else bad=1; echo "$v: OUTPUTS DIFFER" | tee -a "$SUM"; diff "$T/ref" "$T/now" | head; fi; done; return $bad
}
phase() { # sums of the write phase per variant, from the workers' own lines
  python3 - "$OUT" <<'PY' | tee -a "$SUM"
import glob, re, sys, collections
for run in ("warm2400", "deep2400"):
    for v in ("nine", "carriers", "uris", "subset"):
        S = collections.Counter(); n = 0
        for f in glob.glob(f"{sys.argv[1]}/{run}-{v}-*.log"):
            for l in open(f, errors="replace"):
                if ": timing" in l:
                    n += 1
                    for k, t in re.findall(r" (\w+)=(\d+)ms", l.split(" reason=")[0]): S[k] += int(t)
        print(f"{run} {v}: {n} requests, ms:", dict(S.most_common()))
PY
}
checks() { cd "$T/r-subset/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test; }
cold() { # the whole graph, as a first build hands it to four workers; and what the last variant left is what Bazel's build has
  R --tool "nine=$T/bin/nine.aot" --tool "subset=$T/bin/subset.aot" --name cold2400 --sizes=4 --rounds=4 poolv; cd "$(cat "$T/xr")"
  cut -c67- "$T/ref" | xargs -d '\n' sha256sum | cmp - "$T/ref" && echo "cold, subset last: $(wc -l < "$T/ref") files as Bazel's build has them" | tee -a "$SUM"
}
smoke tools
section record record
section all all record
section deep deep record
section phase phase all
section same same record
section tests checks
section cold cold same
cp "$OUT"/*2400*.log "$OUT/logs/" 2>/dev/null || true; rm -f "$OUT"/*2400*.log
finish
