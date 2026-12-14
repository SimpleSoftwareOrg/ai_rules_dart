#!/usr/bin/env bash
# Files and code without a user: runner templates of Android and the web, two registrant stubs, the raw zip reader.
set -euo pipefail
source "$HEAD/.optlab/lib/sides.sh"; sum() { tee -a "$GITHUB_STEP_SUMMARY"; }
printf 'common --noshow_progress\ncommon --color=no\n' >> ~/.bazelrc
for s in BASE HEAD; do cd "${!s}/rules_flutter"; echo "$s: rules_flutter/flutter $(find flutter -type f | wc -l) files, $(find flutter -type f -print0 | xargs -0 cat | wc -c) bytes; zip_reader.dart $(wc -l < flutter/private/tools/zip_reader.dart) lines" | sum; done
cd "$HEAD/rules_flutter"; r=0
bazel test --build_tests_only -k //flutter/... 2>&1 | tee /tmp/t.log | tail -3 || r=1
grep -E "^(ERROR|//.*(FAILED|TIMEOUT|NO STATUS))|^Executed|tests pass" /tmp/t.log | cut -c1-300 | sum
if [ $r = 1 ]; then cd "$BASE/rules_flutter"; echo "the same on main:" | sum; bazel test --build_tests_only -k //flutter/... > /tmp/t0.log 2>&1 || true; grep -E "^(ERROR|//.*(FAILED|TIMEOUT|NO STATUS))|^Executed|tests pass" /tmp/t0.log | cut -c1-300 | sum; fi
for e in linux_example web_example android_template; do cd "$HEAD/rules_flutter/e2e/$e"; bazel build //... 2>&1 | tail -3 | sum; bazel shutdown; done
exit $r
