#!/usr/bin/env bash
# E6: the release archives without the development tools and tests.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
for m in rules_dart rules_flutter; do for s in "A $BASE" "B $HEAD"; do set -- $s; d="$RUNNER_TEMP/ar/$1/$m"; mkdir -p "$d"
  (cd "$2/$m" && git archive --format=tar HEAD .) > "$RUNNER_TEMP/$m.$1.tar"; gzip -nk "$RUNNER_TEMP/$m.$1.tar"; tar -xf "$RUNNER_TEMP/$m.$1.tar" -C "$d"; echo '{}' > /dev/null
  cp -n "$2/$m"/*/private/prebuilt_tools.json "$d"/$([ $m = rules_dart ] && echo dart || echo flutter)/private/ 2>/dev/null || true
  say "- $m $1: $(stat -c %s "$RUNNER_TEMP/$m.$1.tar.gz") bytes compressed, $(du -sb "$d" | cut -f1) bytes and $(find "$d" -type f | wc -l) files unpacked"; done; done
# A consumer of the smaller archives: a pub hub, tests, a binary; and both smoke workspaces, which the registry entries name.
ws use "$RUNNER_TEMP/ar/B" --layers 3 --files 2 --tests 12 --bin; sed -i "s|import .*|import $RUNNER_TEMP/ar/B/rules_dart/dart/consumer.bazelrc|" "$WS/use/.bazelrc"
(cd "$WS/use" && $BZ build //... && $BZ test //... 2>&1 | tail -4 && $BZ shutdown); say "- consumer of the archive: built and tested"
for a in A B; do (cd "$RUNNER_TEMP/ar/$a/rules_dart/e2e/smoke"; $BZ test //... --lockfile_mode=update > "$OUT/smoke-dart-$a.log" 2>&1; r=$?; say "- rules_dart e2e/smoke from archive $a: exit $r, $(grep -E '^Executed' "$OUT/smoke-dart-$a.log" | tail -1)"; $BZ shutdown) || say "- smoke dart $a failed"; done
for a in A B; do (cd "$RUNNER_TEMP/ar/$a/rules_flutter/e2e/smoke"; timeout 900 $BZ build --nobuild //... --lockfile_mode=update --override_module=ai_rules_dart=$RUNNER_TEMP/ar/$a/rules_dart > "$OUT/smoke-flutter-$a.log" 2>&1; r=$?; say "- rules_flutter e2e/smoke analysed from archive $a: exit $r, $(tail -1 "$OUT/smoke-flutter-$a.log")"; $BZ shutdown) || { say "- smoke flutter $a failed"; tail -20 "$OUT/smoke-flutter-$a.log"; }; done
