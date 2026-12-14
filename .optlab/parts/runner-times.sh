# Where a Linux and a web integration test spend their run: marks of the runner in ms, and a warm font cache.
stat() { python3 -I - "$1" "$2" <<'P'
import re, statistics as st, sys, collections
d = collections.defaultdict(list); order = []
for l in open(sys.argv[2], errors="replace"):
    m = re.search(r"MARK (\S+) (\d+)", l)
    if m: d[m[1]].append(int(m[2])); m[1] in order or order.append(m[1])
    m = re.search(r"PASSED in ([\d.]+)s|avg = ([\d.]+)s", l)
    if m: print(sys.argv[1], l.strip())
print(sys.argv[1], "ms since the runner started, median (min..max):", "; ".join(f"{k} {st.median(d[k]):.0f} ({min(d[k])}..{max(d[k])}, n={len(d[k])})" for k in order))
P
}
for w in integration_linux integration_web; do cd "$HEAD/rules_flutter/e2e/$w"; m=""; [ $w = integration_web ] || m="-c dbg"; bz build $m //:app_test
  bazel test $m --runs_per_test=10 --local_test_jobs=1 --test_output=all //:app_test >/tmp/t.log 2>&1 || { tail -60 /tmp/t.log; echo "$w red" | sum; }; stat "$w" /tmp/t.log | sum
  if [ $w = integration_linux ]; then mkdir -p /tmp/fcache; for i in warm 10; do n=10; [ $i = warm ] && n=1; bazel test $m --runs_per_test=$n --local_test_jobs=1 --sandbox_writable_path=/tmp/fcache --test_env=OPTLAB_FCACHE=/tmp/fcache --test_output=all //:app_test >/tmp/t.log 2>&1 || tail -60 /tmp/t.log; done; ls -la /tmp/fcache | head -5; stat "$w, warm font cache" /tmp/t.log | sum; fi
  bazel shutdown; done
