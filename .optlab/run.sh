#!/usr/bin/env bash
# E42 (E40/E41: published outline untouched, output-metadata flag and processwrapper change nothing, trace/explain blind to
# action-cache hits) WHY does a sandboxed outline copy (B, p/sbx.patch) lose the change cut-off? 100 libraries, body edit of
# l0/p0_0. Per arm: Skyframe values of every key naming p0_0 before and after the edit (dump --skyframe=value), a full
# profile (every ACTION_CHECK, i.e. every action-cache check), the json + compact execution logs with spawn metrics.
# Arms: A (main: no-sandbox copy), B (sandboxed copy), Bl (B's rules, --strategy=DartOutlineStable=local).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=1300
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
tree() { case $1 in A) echo "$HEAD" ;; *) echo "$RUNNER_TEMP/arm-B" ;; esac; }
flags() { case $1 in Bl) echo "--strategy=DartOutlineStable=local" ;; *) echo "" ;; esac; }
cat > "$RUNNER_TEMP/body.sh" <<'B'
#!/usr/bin/env bash
sed -i -E "s/x \+ [0-9]+;/x + $RANDOM$RANDOM;/" "$1/l0/p0_0/lib/src/f1.dart"
B
chmod +x "$RUNNER_TEMP/body.sh"
procs() { grep -E "processes" "$1" | tail -1 || true; }
checks() { python3 - "$1" <<'P'
import gzip, json, sys, collections
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]
cats = collections.Counter(e.get("cat", "") for e in ev)
print("categories:", ", ".join(f"{c} {n}" for c, n in cats.most_common() if c))
xs = [e for e in ev if e.get("cat") == "action dependency checking"]
c = collections.Counter(" ".join(e.get("name", "").split(" ")[:2]) + " " + (e.get("args") or {}).get("target", "") for e in xs)
print(f"ACTION_CHECK events: {len(xs)}")
for k, n in sorted(c.items()): print(f"  {n} x {k}")
P
}
st() { find "$1"/bazel-bin/l0/p0_0/ -path '*koutline*' -printf '%P %y ino=%i mode=%m ctime=%C@ mtime=%T@\n' 2>/dev/null | sort; }
dumpv() { # $1 file: Skyframe values of keys naming p0_0 (falls back to all values, filtered here)
  $BZ dump --skyframe=value --skykey_filter='.*p0_0.*' > "$1.raw" 2> "$1.err" || { echo "dump with filter failed: $(tail -3 "$1.err")"; $BZ dump --skyframe=value > "$1.raw" 2>> "$1.err" || echo "dump failed: $(tail -3 "$1.err")"; }
  echo "dump $(basename "$1"): $(wc -c < "$1.raw") bytes, $(wc -l < "$1.raw") lines"; }
diag1() { local v=$1 w=d$1 fl; fl=$(flags "$1")
  ws $w "$(tree $v)" --layers 5 --files 3 --bin; cd "$WS/$w"; last 1 $BZ build $fl //bin:kernel
  "$RUNNER_TEMP/body.sh" "$WS/$w"; $BZ build $fl //bin:kernel > "$OUT/$w-warm.log" 2>&1
  { echo "### $v ($fl)"; echo '```'; echo "warm: $(procs "$OUT/$w-warm.log")"; st "$WS/$w" > "$OUT/$w-st1"; dumpv "$OUT/$w-v1"
    "$RUNNER_TEMP/body.sh" "$WS/$w"
    $BZ build $fl --profile="$OUT/$w.json.gz" --record_full_profiler_data --experimental_profile_include_target_label \
      --execution_log_json_file="$OUT/$w.exec.json" --execution_log_compact_file="$OUT/$w.exec.zst" --experimental_execution_log_spawn_metrics \
      //bin:kernel > "$OUT/$w.log" 2>&1 || { tail -30 "$OUT/$w.log"; echo "retry without execution logs"; "$RUNNER_TEMP/body.sh" "$WS/$w"
      $BZ build $fl --profile="$OUT/$w.json.gz" --record_full_profiler_data --experimental_profile_include_target_label //bin:kernel > "$OUT/$w.log" 2>&1 || tail -30 "$OUT/$w.log"; }
    echo "edit: $(procs "$OUT/$w.log")"; st "$WS/$w" > "$OUT/$w-st2"; dumpv "$OUT/$w-v2"
    echo "-- stat diff"; diff "$OUT/$w-st1" "$OUT/$w-st2" || true
    checks "$OUT/$w.json.gz" || true
    echo "-- spawns in the json execution log: $(grep -c '"mnemonic"' "$OUT/$w.exec.json" || true); mnemonics: $(grep -o '"mnemonic": *"[A-Za-z]*"' "$OUT/$w.exec.json" | sort | uniq -c | tr '\n' ';' || true)"
    echo "-- value lines naming koutline that changed (first 60)"
    diff <(grep -a 'koutline' "$OUT/$w-v1.raw" || true) <(grep -a 'koutline' "$OUT/$w-v2.raw" || true) | cut -c1-600 | head -60 || true
    echo '```'; } 2>&1 | tee -a "$GITHUB_STEP_SUMMARY"
  gzip -f "$OUT/$w-v1.raw" "$OUT/$w-v2.raw" "$OUT/$w.exec.json" || true; $BZ shutdown; }
diag() { git -C "$HEAD" worktree add -q --detach "$(tree B)" HEAD; git -C "$(tree B)" apply "$LAB/p/sbx.patch"
  diag1 A; diag1 B; diag1 Bl; }
section diag diag
