# new.sh WORKSPACE: every library of the workspace itself is new and nothing is built: only fetched and cached things can be reused.
set -euo pipefail
cd "$1"; n=$(date +%s%N)
for f in packages/*/lib/src/*.dart app/lib/main.dart packages/*/test/*.dart; do sed -i.bak '/^\/\/ round /d' "$f"; rm -f "$f.bak"; echo "// round $n" >> "$f"; done
[ "${2:-}" = keep ] || bazel clean
