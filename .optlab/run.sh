#!/usr/bin/env bash
# L7 apk-phases: why RdfApk takes 2.5-4.4 s inside builds of the 20-plugin app (optlab/L7/plugins20) when the same pack
# request takes 0.27 s replayed in a warm worker (#785's microbenchmark, 10-plugin app, 181 MB). Main's rules with a lab
# patch in Apk.pack only: phase times per request (entries, dex, natives, stored, zips, resources, java res, close,
# signer, sign, delete; thread CPU, GC) appended to /tmp/rdfapk-phases.jsonl; with /tmp/rdfapk-replay present the worker
# packs the same request 3 more times right after (same JVM, inputs hot). Per build: Bazel's profile (the RdfApk action's
# span and the events inside it), /proc/meminfo Dirty/Writeback, vmstat. Flow: -c dbg //:app_apk (whole debug APK, 3 ABIs),
# Dart edits and Kotlin edits; then replays; then the same edit after `sync` and after dropping the page cache.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1000
E="$HEAD/rules_flutter/e2e"; P10="$E/android_plugins"; P="$E/android_plugins20"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH"
KT="$P/packages/lab_plugin/android/src/main/kotlin/dev/rdf/lab_plugin/LabPlugin.kt"
PH=/tmp/rdfapk-phases.jsonl
now() { date +%s.%N; }

check() { test -f "$HEAD/.optlab/p20gen/android_model.json"; grep -q "rdfapk-phases" "$HEAD/rules_flutter/flutter/private/android_model/tools/Apk.java"; df -h / /tmp || true; lsblk -d -o NAME,ROTA,SIZE || true; sysctl vm.dirty_ratio vm.dirty_background_ratio vm.dirty_expire_centisecs || true
  grep -m1 "model name" /proc/cpuinfo || true; grep -m1 -o -w "sha_ni" /proc/cpuinfo || echo "no sha_ni"
  head -c 185000000 /dev/urandom > /tmp/sha.bin; local t0=$(date +%s%N); sha256sum /tmp/sha.bin > /dev/null; echo "sha256sum 185 MB: $(( ($(date +%s%N) - t0) / 1000000 )) ms"
  t0=$(date +%s%N); cp /tmp/sha.bin /tmp/sha2.bin; sync; echo "cp+sync 185 MB: $(( ($(date +%s%N) - t0) / 1000000 )) ms"; rm -f /tmp/sha.bin /tmp/sha2.bin; }

flutter_sdk() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 2 flutter --version; echo "Flutter: $((SECONDS - t)) s"
  cp -r "$P10" "$P"; cd "$P"; rm -rf bazel-*
  cp -r "$HEAD/.optlab/p20gen/." "$P/"
  test -f "$KT"
  t=$SECONDS; last 2 flutter pub get; echo "pub get: $((SECONDS - t)) s"
}

mem() { awk '/^(Dirty|Writeback|Cached|MemAvailable):/{printf "%s %d MB  ", $1, $2/1024}' /proc/meminfo; }
inside() { # inside PROFILE: the RdfApk action span and the profile events within it on its thread
  python3 - "$1" <<'Q'
import gzip, json, sys, collections
ev = [e for e in json.load(gzip.open(sys.argv[1]))["traceEvents"] if e.get("ph") == "X"]
acts = [e for e in ev if (e.get("args") or {}).get("mnemonic") == "RdfApk"]
for a in acts:
    s, d, tid = a["ts"], a["dur"], a["tid"]
    sub = collections.defaultdict(float)
    for e in ev:
        if e is a or e["ts"] < s or e["ts"] + e.get("dur", 0) > s + d + 1: continue
        if e["tid"] != tid and e.get("cat") not in ("worker execution", "action processing"): continue
        sub[f'{e.get("cat")}: {e["name"][:70]}'] += e.get("dur", 0) / 1e6
    top = sorted(sub.items(), key=lambda x: -x[1])[:10]
    print(f"  RdfApk span {d/1e6:.3f} s ({a['name'][:60]}); inside: " + "; ".join(f"{k} {v:.3f}" for k, v in top))
Q
}
bb() { # bb TAG: -c dbg //:app_apk with a profile; meminfo before/after; the tool's phase lines of this build
  local tag=$1 t rc=0 n0; t=$(now); n0=$(wc -l < "$PH" 2> /dev/null || echo 0)
  echo "$tag before: $(mem)"
  (cd "$P" && bazel build -c dbg --profile="$O/p-$tag.json.gz" //:app_apk) > "$O/b-$tag.log" 2>&1 || rc=$?
  [ "$rc" = 0 ] || { tail -100 "$O/b-$tag.log"; return 1; }
  echo "$tag: $(python3 -c "print(f'{$(now) - $t:.2f}')") s wall; $(grep -E 'processes' "$O/b-$tag.log" | tail -1)"
  echo "$tag after: $(mem)"
  inside "$O/p-$tag.json.gz"
  tail -n +"$((n0 + 1))" "$PH" 2> /dev/null | sed 's/^/  tool /'
}
dedit() { sed -i "s|title: 'Flutter Demo[^']*'|title: 'Flutter Demo $1'|" "$P/lib/main.dart"; }
kedit() {
  python3 - "$KT" "$1" <<'Q'
import re, sys; p, i = sys.argv[1:]; s = open(p).read(); s2 = re.sub(r'"Android [^"$]*\$', f'"Android lab{i} $', s, count=1)
assert s2 != s, "no Android string in LabPlugin.kt"; open(p, "w").write(s2)
Q
}

clean() {
  vmstat 2 > "$O/vmstat.txt" 2>&1 &
  bb clean
  python3 "$L/prof.py" "$O/p-clean.json.gz" --top 12 | head -20
  ls -lL "$P/bazel-bin/app_apk.apk"
  (cd "$P" && bazel aquery -c dbg 'mnemonic(RdfApk, //:app_apk)' --output=jsonproto 2> /dev/null) > /tmp/aq.json || true
  python3 - /tmp/aq.json <<'Q' || true
import json, sys
d = json.load(open(sys.argv[1])); arts = {a["id"]: a for a in d.get("artifacts", [])}
sets = {s["id"]: s for s in d.get("depSetOfFiles", [])}
def files(ids, seen=None):
    out = []
    for i in ids:
        s = sets[i]; out += s.get("directArtifactIds", []); out += files(s.get("transitiveDepSetIds", []))
    return out
for a in d.get("actions", []):
    n = len(set(files(a.get("inputDepSetIds", []))))
    print(f"RdfApk {a.get('targetId')}: {n} inputs, {len(a.get('arguments', []))} args, exec reqs {a.get('executionInfo')}")
Q
}
edits() {
  local i
  for i in 1 2 3 4; do dedit "d$i"; bb "dart$i"; done
  for i in 1 2 3 4; do kedit "k$i"; bb "kt$i"; done
}
replay() {
  touch /tmp/rdfapk-replay
  dedit r1; bb replay1
  kedit r2; bb replay2
  dedit r3; bb replay3
  rm -f /tmp/rdfapk-replay
  python3 - <<'PY'
import json, statistics as st
rows=[json.loads(l) for l in open('/tmp/rdfapk-phases.jsonl') if l.strip()]
rows=[r for r in rows if r['kind'] in ('asis','unsigned','inplace')]
a=[x for x in rows if x['kind']=='asis']; print('as built: min_sdk', a[0].get('min_sdk') if a else '?', 'flags', repr(a[0].get('flags')) if a else '?')
print('| variant | n | tool total ms median (min..max) | sign ms median | pack before sign ms median | cpu ms median |')
print('|---|---|---|---|---|---|')
for v in ('asis','unsigned','inplace'):
  r=[x for x in rows if x['kind']==v]
  if not r: continue
  t=[x['total'] for x in r]; sg=[x.get('sign',0) for x in r]; pre=[x['total']-x.get('sign',0)-x.get('signer',0)-x.get('delete',0) for x in r]; c=[x['cpu'] for x in r]
  print(f"| {v} | {len(r)} | {st.median(t):.0f} ({min(t)}..{max(t)}) | {st.median(sg):.0f} | {st.median(pre):.0f} | {st.median(c):.0f} |")
A=[x['total'] for x in rows if x['kind']=='asis']; B=[x['total'] for x in rows if x['kind']=='inplace']
d=[b-a for a,b in zip(A,B)]; w=sum(1 for x in d if x<0); n=len(d)
from math import comb
p=min(1.0, 2*sum(comb(n,i) for i in range(0, min(w, n-w)+1))/2**n) if n else 1
print(f"inplace - asis per round: median {st.median(d):.0f} ms, inplace faster {w}/{n}, sign test p {p:.4f}")
PY
  cmp /tmp/rdfapk-replay-asis.apk /tmp/rdfapk-replay-inplace.apk && echo "SAME BYTES: asis and inplace (last round)"
  ls -l /tmp/rdfapk-replay-*.apk; rm -f /tmp/rdfapk-replay-*.apk
  wc -l /tmp/rdfapk-args-*.txt | tail -3
  grep -c -- "--java-res" /tmp/rdfapk-args-*.txt | head -3; grep -c -- "--zip" /tmp/rdfapk-args-*.txt | head -3; grep -c -- "--native" /tmp/rdfapk-args-*.txt | head -3
  cp /tmp/rdfapk-args-*.txt "$O/" 2> /dev/null || true
}
flush() {
  local i
  for i in 1 2; do dedit "s$i"; sync; echo "synced: $(mem)"; bb "sync$i"; done
  for i in 1 2; do dedit "c$i"; sync; echo 3 | sudo tee /proc/sys/vm/drop_caches > /dev/null; echo "dropped: $(mem)"; bb "cold$i"; done
  dedit e1; bb after
  kill %1 2> /dev/null || true; pkill vmstat || true
  cp "$PH" "$O/" 2> /dev/null || true
}

# Round 2 of optlab/L7/l8split rides along (its rules and tools are merged here; debug builds do not use them): the
# tests that cover the split L8 (flag default true), after the measurements.
l8tests() {
  (cd "$P" && bazel shutdown) || true
  cd "$HEAD/rules_flutter/e2e/android_plugins"; local t=$SECONDS
  last 25 bazel test -c opt --test_output=errors //:app_release_test //:app_release_armeabi_v7a_test //:app_release_x86_64_test //:app_release_bundle_test //:app_profile_test
  echo "e2e: $((SECONDS - t)) s"
  bazel aquery -c opt 'mnemonic("RdfL8.*", //:app_release_apk + //:app_profile_apk)' --output=summary 2> /dev/null | tail -12 || true
  bazel shutdown
  cd "$HEAD/rules_flutter"; t=$SECONDS
  last 15 bazel test --test_output=errors //flutter/private/android_model/...
  echo "android_model tests: $((SECONDS - t)) s"; bazel shutdown
}

smoke check
section flutter_sdk flutter_sdk
section clean clean flutter_sdk
section edits edits clean
section replay replay clean
finish
