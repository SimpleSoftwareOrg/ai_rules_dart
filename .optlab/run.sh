#!/usr/bin/env bash
# Linux: are the `exe` tools kernel_filter, macho_edit, merge_plists (and the rest of rules_flutter's and rules_dart's
# tools) byte-identical when built in two checkouts at different paths, each with its own output base, no cache?
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" C2="$RUNNER_TEMP/elsewhere/deeper/checkout"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
T="//flutter/private/tools:kernel_filter //flutter/private/tools:macho_edit //flutter/private/tools:merge_plists //flutter/private/tools:extract_library_tags //flutter/private/tools:defines_files //flutter/private/tools:web_guard"
b() { (cd "$1/rules_flutter"; bazel --output_base="$2" build --repository_cache="$RUNNER_TEMP/rc" --color=no --curses=no $T --execution_log_json_file="$RUNNER_TEMP/$3.json") > "$OUT/$3.log" 2>&1 || { tail -100 "$OUT/$3.log"; return 1; }; say "$3: $(grep -E 'processes?:' "$OUT/$3.log")"; }
setup() { mkdir -p "$(dirname "$C2")"; git -C "$HEAD" worktree add --detach "$C2" HEAD; }
one() { b "$HEAD" "$RUNNER_TEMP/ob1" one; }
two() { b "$C2" "$RUNNER_TEMP/ob2" two; }
cmpit() { local f rel n=0 d=0
  for f in $(find "$RUNNER_TEMP/ob1/execroot/_main/bazel-out" -path '*/bin/*' -type f \( -path '*private/tools*' \) ! -path '*.runfiles/*' ! -name '*.params' | sort); do
    rel="${f#$RUNNER_TEMP/ob1/}"; [ -f "$RUNNER_TEMP/ob2/$rel" ] || continue; n=$((n + 1))
    cmp -s "$f" "$RUNNER_TEMP/ob2/$rel" || { d=$((d + 1)); say "DIFFERENT: ${rel##*/bin/}"; }
  done
  say "Linux: $n tool outputs (kernels, snapshots, executables) compared between two checkouts, $d differ"
  for t in kernel_filter macho_edit merge_plists; do f=$(find "$RUNNER_TEMP/ob1/execroot/_main/bazel-out" -path "*/bin/flutter/private/tools/$t" -type f | head -1); say "$t: $(file -b "$f" | cut -c1-60), $(stat -c %s "$f") B, sha $(sha256sum "$f" | cut -c1-16) / $(sha256sum "${f/ob1/ob2}" | cut -c1-16)"; done
}
section setup setup
section one one setup
section two two one
section cmp cmpit two
finish
