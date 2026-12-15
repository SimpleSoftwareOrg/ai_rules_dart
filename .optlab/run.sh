#!/usr/bin/env bash
# F2: hermeticity of the tools, test runners and coverage. Each workspace is built and tested twice in one output base:
# with the usual sandbox, then after `bazel clean`, without a disk cache, in the hermetic Linux sandbox (only declared
# inputs, hard-linked; / not mounted except the system directories below, so no $HOME, /opt, /usr/local, output base or
# host SDK), /tmp (hermetic by default in Bazel 9: the flag is gone), no network, sandboxed workers, --sandbox_debug. Reported: actions and tests that fail only
# there, outputs whose bytes differ, and every file an action left in its sandbox (a write outside its outputs).
# F6: which coverage VM flags work in the hermetic sandbox (no SDK file but the declared runtime_files): main,
# v-covlegacy (--disable-experimental-vm-service, #829/#832), v-nodds (#377's nine + #795 + #796 --no-dds),
# v-covherm (legacy service + --no-dds). Compiles come from a shared disk cache (f2: hermetic-clean); the test runs.
set -euo pipefail
export SECTION_LIMIT=900 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; mkdir -p "$T/h"
M=(); for p in /bin /usr/bin /lib /lib64 /usr/lib /usr/libexec /usr/share /etc; do [ -e "$p" ] && M+=("--sandbox_add_mount_pair=$p"); done
H=(--experimental_use_hermetic_linux_sandbox "${M[@]}" --nosandbox_default_allow_network
   --sandbox_fake_username --sandbox_fake_hostname --worker_sandboxing --noworker_multiplex --experimental_worker_sandbox_hardening
   --sandbox_debug --noreuse_sandbox_directories --disk_cache= --keep_going --nocache_test_results)
sums() { # OB > file: digest of every file Bazel wrote under bazel-out, test logs and runfiles trees left out
  [ -d "$1/execroot/_main/bazel-out" ] || return 0
  (cd "$1/execroot/_main/bazel-out" && find . -type f ! -path '*/testlogs/*' ! -path '*.runfiles/*' ! -name '*runfiles_manifest' ! -name MANIFEST -print0 | sort -z | xargs -0 -r sha256sum)
}
compare() { python3 - "$@" <<'PY'
import sys, collections, re
def load(p): return {l[66:].strip(): l[:64] for l in open(p) if len(l) > 66}
a, b, name = load(sys.argv[1]), load(sys.argv[2]), sys.argv[3]
miss = sorted(set(a) - set(b)); extra = sorted(set(b) - set(a)); diff = sorted(k for k in set(a) & set(b) if a[k] != b[k])
print(f"{name}: {len(a)} outputs with the usual sandbox, {len(b)} hermetic; {len(miss)} missing in the hermetic build, {len(extra)} only there, {len(diff)} differ")
for title, xs in (("differ", diff), ("missing", miss), ("only hermetic", extra)):
    g = collections.Counter(re.sub(r"\d+", "N", re.sub(r"^\./[^/]+/bin/", "", k)) for k in xs)
    for k, n in g.most_common(25): print(f"  {title}: {n} x {k}")
PY
}
scan() { # OB STAMP NAME: files left in sandboxes and worker directories (one link: not an input), by place
  local ob=$1; find "$ob/sandbox" "$ob/bazel-workers" -type f -links 1 -newer "$2" ! -name '*.log' 2> /dev/null > "$T/h/$3-left.txt" || true
  python3 - "$T/h/$3-left.txt" "$3" <<'PY'
import sys, collections, re
c = collections.Counter(); kinds = collections.Counter()
for l in open(sys.argv[1]):
    p = l.strip()
    p = re.sub(r".*/sandbox/[^/]+/\d+/", "<sb>/", p); p = re.sub(r".*/bazel-workers/", "<workers>/", p)
    k = "tmp" if "_hermetic_tmp" in p or "/_tmp/" in p else "test tmp/outputs" if "/testlogs/" in p else "other"
    kinds[k] += 1; c[(k, re.sub(r"\d+", "N", p))] += 1
print(f"{sys.argv[2]}: files actions left behind (not inputs, not outputs): {dict(kinds)}")
for (k, p), n in sorted(c.items(), key=lambda kv: (kv[0][0] != "other", -kv[1]))[:60]: print(f"  [{k}] {n} x {p}")
PY
}
failures() { # LOG: actions and tests that failed
  grep -E '^ERROR: .*(failed|error executing|Executing genrule)|FAILED in|TIMEOUT in|NO STATUS|INCOMPLETE|FAILED TO BUILD|Unable to find|Permission denied|No such file|Read-only file' "$1" | sort | uniq -c | sort -rn | head -60 || echo "  no failure lines"
}
failedlogs() { # OB: last lines of each failed test's log
  local l; for l in $(find -L "$1/execroot/_main/bazel-out" -path '*/testlogs/*' -name test.xml 2> /dev/null | xargs -r grep -l '<failure\|<error' 2> /dev/null | head -8); do
    echo "---- ${l%/test.xml}/test.log"; tail -25 "${l%/test.xml}/test.log" 2> /dev/null || true; done
}
herm() { # NAME DIR TESTS...: the usual sandbox, then hermetic; TESTS are the targets of `bazel test`
  local n=$1 d=$2 ob="$T/ob-$1" rc; shift 2; cd "$d"
  rc=0; bazel --output_base="$ob" build --disk_cache="$T/dc" --keep_going //... > "$OUT/logs/$n-build.log" 2>&1 || rc=$?
  echo "$n usual build: exit $rc"; [ $rc = 0 ] || { failures "$OUT/logs/$n-build.log"; tail -40 "$OUT/logs/$n-build.log"; }
  rc=0; bazel --output_base="$ob" test --disk_cache="$T/dc" --keep_going "$@" > "$OUT/logs/$n-test.log" 2>&1 || rc=$?
  echo "$n usual test: exit $rc, $(grep -h '^Executed' "$OUT/logs/$n-test.log" || true)"; [ $rc = 0 ] || failures "$OUT/logs/$n-test.log"
  sums "$ob" > "$T/h/$n-usual.sha"
  bazel --output_base="$ob" clean; touch "$T/h/$n.stamp"; sleep 1
  rc=0; bazel --output_base="$ob" build "${H[@]}" //... > "$OUT/logs/$n-hbuild.log" 2>&1 || rc=$?
  echo "$n HERMETIC build: exit $rc" | tee -a "$SUM"; failures "$OUT/logs/$n-hbuild.log" | tee -a "$SUM"
  rc=0; bazel --output_base="$ob" test "${H[@]}" "$@" > "$OUT/logs/$n-htest.log" 2>&1 || rc=$?
  echo "$n HERMETIC test: exit $rc, $(grep -h '^Executed' "$OUT/logs/$n-htest.log" || true)" | tee -a "$SUM"; failures "$OUT/logs/$n-htest.log" | tee -a "$SUM"
  failedlogs "$ob"
  sums "$ob" > "$T/h/$n-hermetic.sha"
  compare "$T/h/$n-usual.sha" "$T/h/$n-hermetic.sha" "$n" | tee -a "$SUM"
  scan "$ob" "$T/h/$n.stamp" "$n" | tee -a "$SUM"
}
TREES="main:BASE leg:v-covlegacy nodds:v-nodds herm:v-covherm"
first() {
  local t n r; for t in $TREES; do n=${t%%:*}; r=${t#*:}
    if [ "$r" = BASE ]; then ln -s "$BASE" "$T/r-$n"; else git -C "$HEAD" worktree add --detach "$T/r-$n" "origin/optlab/L3/$r" > /dev/null; fi
    gen "$T/w-$n" "$T/r-$n" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
    (cd "$T/w-$n" && bazel --output_base="$T/ob-$n" build --disk_cache="$T/dc" //tests:t0_test > "$OUT/logs/build-$n.log" 2>&1) || { tail -60 "$OUT/logs/build-$n.log"; return 1; }
  done
}
covmatrix() {
  local t n rc tl; for t in $TREES; do n=${t%%:*}; cd "$T/w-$n"; tl="$T/w-$n/bazel-testlogs/tests/t0_test"
    rc=0; bazel --output_base="$T/ob-$n" coverage --disk_cache="$T/dc" --nocache_test_results --instrumentation_filter=^// //tests:t0_test > "$OUT/logs/cov-$n.log" 2>&1 || rc=$?
    cat "$tl/coverage.dat" > "$T/h/$n-usual.dat" 2> /dev/null || : > "$T/h/$n-usual.dat"
    echo "$n usual sandbox: exit $rc, $(grep -c '^DA:' "$T/h/$n-usual.dat" || true) DA" | tee -a "$SUM"
    rc=0; timeout 300 bazel --output_base="$T/ob-$n" coverage --disk_cache="$T/dc" "${H[@]}" --instrumentation_filter=^// //tests:t0_test > "$OUT/logs/hcov-$n.log" 2>&1 || rc=$?
    cat "$tl/coverage.dat" > "$T/h/$n-herm.dat" 2> /dev/null || : > "$T/h/$n-herm.dat"
    echo "$n HERMETIC: exit $rc, $(grep -c '^DA:' "$T/h/$n-herm.dat" || true) DA, LCOV vs usual: $(cmp -s "$T/h/$n-usual.dat" "$T/h/$n-herm.dat" && echo identical || echo DIFFERS); $(grep -h 'PASSED in\|FAILED in\|TIMEOUT in' "$OUT/logs/hcov-$n.log" | tr -s ' ' | head -1)" | tee -a "$SUM"
    [ "$rc" = 0 ] || { echo "---- test.log of $n (hermetic)"; tail -30 "$tl/test.log" 2> /dev/null | cut -c1-300 | tee -a "$SUM"; }
    bazel --output_base="$T/ob-$n" shutdown
  done
}
smoke first
section covmatrix covmatrix
finish
