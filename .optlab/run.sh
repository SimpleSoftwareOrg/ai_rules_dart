#!/usr/bin/env bash
# The Swift worker of rules_swift is compiled from source in the first iOS build. -O2 (the exec default) against -O0 for its C++: time of a clean build and of an edit, without a disk cache.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" W="$RUNNER_TEMP/w"
echo "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')" | tee -a "$GITHUB_STEP_SUMMARY"
now() { python3 -c 'import time; print(time.time())'; }
B() { local side="$1"; shift; (cd "$W/$side"; bazel --output_base="$W/ob-$side" "$@"); }
setup() {
  mkdir -p "$W/o2"; cd "$W/o2"; cp "$HEAD/rules_flutter/.bazelversion" .
  printf 'module(name = "w")\nbazel_dep(name = "apple_support", version = "2.9.1")\nbazel_dep(name = "rules_swift", version = "4.1.2")\n' > MODULE.bazel
  printf 'load("@rules_swift//swift:swift.bzl", "swift_library")\nswift_library(name = "lib", module_name = "Lib", srcs = ["a.swift"])\n' > BUILD.bazel
  printf 'public func f() -> Int { return 1 }\n' > a.swift; : > .bazelrc; cp -R . "$W/o0"
  echo 'build --host_per_file_copt=.*/(abseil-cpp|rules_swift|protobuf|nlohmann_json|upb|zlib)[^/]*/.*\.(cc|cpp|c)$@-O0,-g0' > "$W/o0/.bazelrc"
  for s in o2 o0; do last 5 B $s build //:lib --profile="$OUT/first-$s.json.gz"; python3 "$L/prof.py" "$OUT/first-$s.json.gz" "$s" 15; done
  B o0 aquery 'mnemonic("CppCompile", deps(//:lib))' --output=commands 2>/dev/null | grep -oE ' -O[0-3s]( |$)| -g0' | sort | uniq -c
  for s in o2 o0; do B $s aquery 'mnemonic("CppCompile|ObjcCompile", deps(//:lib))' --output=summary 2>/dev/null | sed -n 1,12p; ls -l "$W/$s"/bazel-out/*/bin/external/rules_swift+/tools/worker/worker* | head -4; done
}
clean_pairs() { # every side: bazel clean, then the build
  local i s; for i in 1 2 3 4 5; do for s in $([ $((i % 2)) = 0 ] && echo "o2 o0" || echo "o0 o2"); do
    B $s clean > /dev/null 2>&1; a=$(now); last 1 B $s build //:lib; python3 -c "import time; print('clean $s %.2f' % (time.time() - $a))" | tee -a "$OUT/times.txt"; done; done
}
edit_pairs() {
  local i s; for i in $(seq 1 12); do for s in $([ $((i % 2)) = 0 ] && echo "o2 o0" || echo "o0 o2"); do
    echo "public func g$i() -> Int { return $i }" >> "$W/$s/a.swift"; a=$(now); last 1 B $s build //:lib > /dev/null; python3 -c "import time; print('edit $s %.2f' % (time.time() - $a))" | tee -a "$OUT/times.txt"; done; done
}
result() { python3 - "$OUT/times.txt" <<'P'
import statistics as st, sys
r = [l.split() for l in open(sys.argv[1])]
for k in ("clean", "edit"):
    a, b = [[float(x[2]) for x in r if x[:2] == [k, s]] for s in ("o2", "o0")]
    print("%s: O2 %.2f s (%.2f-%.2f), O0 %.2f s (%.2f-%.2f), O0 faster in %d of %d" % (k, st.median(a), min(a), max(a), st.median(b), min(b), max(b), sum(y < x for x, y in zip(a, b)), len(a)))
P
cmp "$W/o2/bazel-bin/lib.swiftmodule" "$W/o0/bazel-bin/lib.swiftmodule" || ls -l "$W"/o?/bazel-bin/*; }
section setup setup
section clean_pairs clean_pairs setup
section edit_pairs edit_pairs setup
section result result edit_pairs
finish
