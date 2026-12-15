#!/usr/bin/env bash
# R2 (cost for #939): remote executor with the DEFAULT strategies and --remote_download_minimal: main runs each outline copy
# locally (downloads the raw outline, uploads the copy), nr runs it remotely. Every round adds a function to every x.dart, so all
# 100 modules and copies run again (no remote cache hits: a random name per arm and round). Then the same with 10 ms netem delay
# host -> Buildbarn.
# R1: which of the rules' actions can never run remotely? Remote execution with NO local fallback (--spawn_strategy=remote)
# against Buildbarn on this runner (bb-deployments' docker-compose: frontend, 2 storage shards, scheduler, the hardlinking
# worker and its Ubuntu 22.04 runner container, network none). Arms: main (84f5bd130 as is), rl (#906's fix: cp -RL,
# no-remote-exec kept), nr (cp -RL, no execution requirements at all). Dart: 60 libraries (3 layers x 20, 3 files), 6 tests,
# kernel + exe binaries. Flutter: the perf tool's app61k-tiny (debug, its tests, release).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=700 SECTION_LIMIT=1200
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"
BB="$RUNNER_TEMP/bbd"; W=worker-hardlinking-ubuntu22-04
IMG='docker://ghcr.io/catthehacker/ubuntu:act-22.04@sha256:dd7654ffb01d5b7b54b23b9ce928a1f7f2d08c7b3d7e320b6574b55d7ccde78b'
RX="--remote_executor=grpc://localhost:8980 --remote_instance_name=hardlinking --remote_default_exec_properties=OSFamily=linux --remote_default_exec_properties=container-image=$IMG --remote_timeout=600 --remote_download_minimal --jobs=16"
trees() { [ -d "$V/nr" ] && return 0; local a; for a in main nr; do git -C "$HEAD" worktree add -q --detach "$V/$a" HEAD; done
  git -C "$V/nr" apply "$LAB/p/nr.patch"; git -C "$V/nr" diff --stat; }
bblogs() { (cd "$BB/docker-compose" && docker compose ps -a && docker compose logs --tail 40) || true; }
bb_up() { git clone -q --depth 1 https://github.com/buildbarn/bb-deployments "$BB"; git -C "$BB" log -1 --format='bb-deployments %H %cd'
  cd "$BB/docker-compose"
  sed -i 's/maximumCacheSizeBytes: 1024 \* 1024 \* 1024/maximumCacheSizeBytes: 12 * 1024 * 1024 * 1024/; s/maximumCacheFileCount: 10000/maximumCacheFileCount: 400000/' config/$W.jsonnet
  sed -i 's/sizeBytes: 32 \* 1024 \* 1024 \* 1024/sizeBytes: 8 * 1024 * 1024 * 1024/' config/storage.jsonnet
  grep -nE 'maximumCache|32 \*|8 \* 1024' config/$W.jsonnet config/storage.jsonnet
  mkdir -p volumes; mkdir -m 0777 volumes/$W volumes/$W/build volumes/$W/cs volumes/$W/cs/persistent_state; mkdir -m 0700 volumes/$W/cache
  mkdir -p volumes/storage-{ac,cs,cms,fsac}-{0,1}/persistent_state; chmod 0700 volumes/storage-{ac,cs,cms,fsac}-{0,1}/{,persistent_state}
  docker compose up -d --quiet-pull frontend storage-0 storage-1 scheduler runner-installer $W runner-hardlinking-ubuntu22-04
  df -h / "$RUNNER_TEMP" | tail -2
  # Probe: a genrule that only the remote runner can run.
  local p="$WS/probe" i rc=1; mkdir -p "$p"; cp "$HEAD/rules_dart/.bazelversion" "$p/"; echo 'module(name = "probe")' > "$p/MODULE.bazel"
  printf 'genrule(name = "g", outs = ["o.txt"], cmd = "(uname -a; id; cat /etc/os-release | head -2; ls /) > $@")\n' > "$p/BUILD.bazel"
  cd "$p"; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if $BZ build --spawn_strategy=remote $RX --remote_download_toplevel //:g > "$OUT/probe.log" 2>&1; then rc=0; break; fi; sleep 10; done
  tail -5 "$OUT/probe.log"; [ "$rc" = 0 ] || { tail -60 "$OUT/probe.log"; bblogs; return 1; }
  cat bazel-bin/o.txt; $BZ shutdown; }
init() { trees; bb_up; }
# try LOG CMD...: runs CMD in the current directory, never fails; prints exit code, processes, failing mnemonics and errors
try() { local log="$OUT/$1.log" rc=0 t=$SECONDS; shift; "$@" > "$log" 2>&1 || rc=$?
  say "- \`$(echo "$*" | sed "s#$BZ#bazel#; s#$RX#\$RX#")\` in $(basename "$PWD"): exit $rc in $((SECONDS - t)) s; $(grep -E 'processes' "$log" | tail -1)"
  say "  $(grep -E 'Executed .* out of|tests pass|test(s)? (passed|failed)' "$log" | tail -2 | paste -sd' ' -)"
  if [ "$rc" != 0 ]; then
    say "  strategy failures: $(grep -oE '[A-Za-z]+ spawn cannot be executed with any of the available strategies: \[[^]]*\]' "$log" | sort | uniq -c | paste -sd';' -)"
    say "  failed actions by progress message: $(grep -E '^ERROR: .* failed: ' "$log" | sed -E 's/^ERROR: [^ ]+ ([A-Z][a-z]+ [a-zA-Z]+).*/\1/' | sort | uniq -c | paste -sd';' -)"
    grep -E '^ERROR|^FAIL|cannot be executed' "$log" | sed -E 's#/home/runner/work/_temp#$T#g' | awk '!seen[$0]++' | head -20 | tee -a "$GITHUB_STEP_SUMMARY" || true
    grep -B2 -A25 -m3 -E '^ERROR: .* failed: \(Exit' "$log" | head -90 || true
  fi; return 0; }
# hashes NAME: sha256 of every kernel output under bazel-bin (dill, kmod, koutline, klib files and directories)
hashes() { (cd bazel-bin && find -L . -type f | grep -E '\.(dill|kmod|koutline|klib)(\.raw)?(/|$)' | sort | xargs -r sha256sum) > "$OUT/h-$1.txt" || true; say "  $1: $(wc -l < "$OUT/h-$1.txt") kernel output files hashed"; }
cmpw() { python3 - "$OUT/h-$1.txt" "$OUT/h-$2.txt" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import sys
a, b = ({l.split()[1]: l.split()[0] for l in open(f) if l.strip()} for f in sys.argv[1:3])
same = sum(1 for k in a if k in b and a[k] == b[k]); diff = [k for k in a if k in b and a[k] != b[k]]
print(f"- compare {sys.argv[1].split('/')[-1]} vs {sys.argv[2].split('/')[-1]}: {same} identical, {len(diff)} differ, {len(set(a) - set(b))} only left, {len(set(b) - set(a))} only right")
for k in diff[:15]: print("  differs:", k)
P
}

salt() { echo "cd $WS/d$1 && find l* -name x.dart | xargs sed -i '\$a int salt'\$RANDOM\$RANDOM'() => 1;'"; }
bld() { echo "cd $WS/d$1 && $BZ build $RX //bin:kernel"; }
prep() { local a; for a in main nr; do ws d$a "$V/$a" --layers 5 --files 3 --bin; (cd "$WS/d$a"; last 2 $BZ build $RX //bin:kernel
    bash -c "$(salt $a)"; try r2-$a-counts $BZ build $RX //bin:kernel); done; }
timing() { python3 "$LAB/rr.py" "salted API edit of all 100 libraries, remote executor, default strategies, minimal download" 6 1 \
    "main=$(salt main);;;$(bld main)" "nr=$(salt nr);;;$(bld nr)"; }
delay() { local br; br="br-$(docker network inspect docker-compose_default -f '{{.Id}}' | cut -c1-12)"; sudo modprobe sch_netem || true; sudo tc qdisc add dev "$br" root netem delay 10ms
  tc qdisc show dev "$br"; ping -c 2 "$(docker inspect docker-compose-frontend-1 -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')" | tail -1 || true
  python3 "$LAB/rr.py" "the same with 10 ms delay host to Buildbarn" 5 1 "main=$(salt main);;;$(bld main)" "nr=$(salt nr);;;$(bld nr)"
  for a in main nr; do (cd "$WS/d$a"; bash -c "$(salt $a)"; try r2-$a-counts-delay $BZ build $RX //bin:kernel); done; }
smoke init
section prep prep
section timing timing prep
section delay delay prep
(cd "$BB/docker-compose" && docker compose logs > "$OUT/bb.log" 2>&1) || true
finish
