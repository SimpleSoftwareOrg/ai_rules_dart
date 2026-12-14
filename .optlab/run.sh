#!/usr/bin/env bash
# Headless runtimes of the integration tests: pinned archives fetched at once (B) against one after another (A).
set -euo pipefail
source "$HEAD/.optlab/lib/sides.sh"
sum() { tee -a "$GITHUB_STEP_SUMMARY"; }
printf 'common --noshow_progress\ncommon --color=no\ncommon --repo_contents_cache=\n' >> ~/.bazelrc
WA="$BASE/rules_flutter/e2e" WB="$HEAD/rules_flutter/e2e"; R="@@ai_rules_flutter++flutter+flutter"
fetch() { echo "cd $1; bazel fetch --force --repository_cache=/tmp/rc --repo=$R$2"; }
tree() { (cd "$(cd "$1" && bazel info output_base 2>/dev/null)/external/ai_rules_flutter++flutter+flutter$2" && { find . -type f -printf '%m %p ' -exec sha256sum {} \; ; find . -type l -printf 'l %p %l\n'; } | sort | tee "/tmp/tree$3" | sha256sum | cut -c1-16; wc -l < "/tmp/tree$3"; du -sm . | cut -f1); }
ab() { # app, repository, pairs cold, pairs warm
  local a="$WA/$1" b="$WB/$1" t; a="$WA/$1"; b="$WB/$1"
  bash -ec "$(fetch "$a" "$2")" 2>&1 | tail -3; bash -ec "$(fetch "$b" "$2")" 2>&1 | tail -3
  t="$(tree "$a" "$2" A | paste -sd' ')"; echo "\`$2\` hash of every path, mode and byte, files, MB: A $t, B $(tree "$b" "$2" B | paste -sd' ')" | sum; diff /tmp/treeA /tmp/treeB | head -20 || true
  python3 "$AB" --name "fetch $2, empty repository cache" --pairs "$3" --warmup 0 --prep-a "rm -rf /tmp/rc" --prep-b "rm -rf /tmp/rc" --a "$(fetch "$a" "$2")" --b "$(fetch "$b" "$2")"
  [ "$4" = 0 ] || python3 "$AB" --name "fetch $2, from the repository cache" --pairs "$4" --warmup 1 --a "$(fetch "$a" "$2")" --b "$(fetch "$b" "$2")"
}
ab integration_linux _linux_headless_runtime 7 10
(cd "$WB/integration_linux" && bazel test //... --test_output=errors 2>&1 | tail -12 | sum; bazel shutdown); (cd "$WA/integration_linux" && bazel shutdown)
ab integration_web _chrome_headless_shell 10 0
(cd "$WB/integration_web" && bazel test //... --test_output=errors 2>&1 | tail -12 | sum; bazel shutdown); (cd "$WA/integration_web" && bazel shutdown)
df -h / | sum
ab integration_android _android_headless_runtime 3 0
(cd "$HEAD/rules_flutter" && bazel test //flutter/tests:all 2>&1 | tail -40 | grep -v PASSED | sum)
