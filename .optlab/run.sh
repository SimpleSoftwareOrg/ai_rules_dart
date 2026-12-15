#!/usr/bin/env bash
# R1: which of the rules' actions can never run remotely? Remote execution with NO local fallback (--spawn_strategy=remote)
# against Buildbarn on this runner (bb-deployments' docker-compose: frontend, 2 storage shards, scheduler, the hardlinking
# worker and its Ubuntu 22.04 runner container, network none). Arms: main (84f5bd130 as is), rl (#906's fix: cp -RL,
# no-remote-exec kept), nr (cp -RL, no execution requirements at all). Dart: 60 libraries (3 layers x 20, 3 files), 6 tests,
# kernel + exe binaries. Flutter: the perf tool's app61k-tiny (debug, its tests, release).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=700 SECTION_LIMIT=1200
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"
BB="$RUNNER_TEMP/bbd"; W=worker-hardlinking-ubuntu22-04
IMG='docker://ghcr.io/catthehacker/ubuntu:act-22.04@sha256:dd7654ffb01d5b7b54b23b9ce928a1f7f2d08c7b3d7e320b6574b55d7ccde78b'
RX="--remote_executor=grpc://localhost:8980 --remote_instance_name=hardlinking --remote_default_exec_properties=OSFamily=linux --remote_default_exec_properties=container-image=$IMG --remote_timeout=600 --remote_download_outputs=all --jobs=16"
trees() { [ -d "$V/nr" ] && return 0; local a; for a in main rl nr; do git -C "$HEAD" worktree add -q --detach "$V/$a" HEAD; done
  git -C "$V/rl" apply "$LAB/p/rl.patch"; git -C "$V/nr" apply "$LAB/p/nr.patch"; git -C "$V/nr" diff --stat; }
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
    if $BZ build --spawn_strategy=remote $RX //:g > "$OUT/probe.log" 2>&1; then rc=0; break; fi; sleep 10; done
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
dart() { local a; for a in main rl nr; do ws d$a "$V/$a" --layers 3 --files 3 --tests 6 --bin; (cd "$WS/d$a"
    try dart-$a-remote $BZ test --keep_going --spawn_strategy=remote $RX //... //bin:kernel //bin:exe
    if [ $a = nr ]; then hashes dart-nr-remote; fi
    if [ $a = main ]; then try dart-main-rexec-fallback $BZ test --keep_going $RX //... //bin:kernel //bin:exe; hashes dart-main-fallback; fi
    $BZ shutdown); done
  cmpw dart-main-fallback dart-nr-remote; }
gen61() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --profile="$1" --repo="$V/main" --out="$2"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown); }
arm() { cp -a "$1" "$WS/$2$3"; (cd "$WS/$2$3"; { grep -rlF "$V/main" . --include='*.bazel' --include='.bazelrc' --include='*.bazelrc' --include='*.lock' || true; } | xargs -r sed -i "s#$V/main#$V/$3#g"); }
flutter() { local a t; gen61 app61k-tiny "$RUNNER_TEMP/tiny"
  for a in main nr; do arm "$RUNNER_TEMP/tiny" t $a; (cd "$WS/t$a"
    t=$($BZ query 'tests(//...)' 2>/dev/null | paste -sd' ' -); say "- tests of the tiny app: $(echo $t | wc -w)"
    try fl-$a-remote-dbg $BZ build --keep_going --spawn_strategy=remote $RX -c dbg //app:app
    if [ $a = nr ]; then hashes fl-nr-dbg; fi
    if [ $a = main ]; then try fl-main-dbg-fallback $BZ build --keep_going $RX -c dbg //app:app; hashes fl-main-dbg-fallback; fi
    try fl-$a-remote-test $BZ test --keep_going --spawn_strategy=remote $RX $t
    try fl-$a-remote-rel $BZ build --keep_going --spawn_strategy=remote $RX //app:app
    $BZ shutdown); done
  cmpw fl-main-dbg-fallback fl-nr-dbg; }
smoke init
section dart dart
section flutter flutter
(cd "$BB/docker-compose" && docker compose logs > "$OUT/bb.log" 2>&1) || true
finish
