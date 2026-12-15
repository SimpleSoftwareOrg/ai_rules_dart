#!/usr/bin/env bash
# L7 parity-windows round 3: are the rules' Windows bundles the same bytes when two checkouts build them? e2e/windows_example
# (the `flutter create` runner) built cold (no disk cache, own output base) in its own directory and in a copy at another
# path, -c opt and -c dbg; bundles compared file by file, and every action output through the execution logs
# (lib/exlogcmp.py). Rounds 1-2 (parity with `flutter build windows`) are in the history of this branch.
set -uo pipefail
export MSYS2_ARG_CONV_EXCL="*"
for v in BASE HEAD GITHUB_WORKSPACE RUNNER_TEMP GITHUB_STEP_SUMMARY; do eval "export $v=\"\${$v//\\\\//}\""; done
PY=python3; { command -v python3 > /dev/null && python3 -c 1 2> /dev/null; } || PY=python
export PY PYTHONIOENCODING=utf-8
. "$HEAD/.optlab/sections.sh"
export SECTION_LIMIT=900 SMOKE_LIMIT=120
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
E2="$HEAD/rules_flutter/e2e"

check() { $PY -m py_compile "$L/wincmp.py" "$L/exlogcmp.py"; test -d "$E2/windows_example"; }
copy() { cp -r "$E2/windows_example" "$E2/wx_other_checkout"; rm -rf "$E2/wx_other_checkout"/bazel-*; ls "$E2/wx_other_checkout"; }
bz() { # WS OB MODE TAG
  cd "$E2/$1"; local t=$SECONDS
  last 5 bazel "--output_base=$2" build --repository_cache=C:/rc --disk_cache= -c "$3" "--execution_log_json_file=$O/exlog-$4.json" //:app
  echo "$4: $((SECONDS - t)) s"
  local d; d=$(bazel "--output_base=$2" cquery -c "$3" --output=files //:app 2> /dev/null | tr -d '\r' | head -1)
  rm -rf "$O/$4"; mkdir -p "$O/$4"; cp -r "$d/." "$O/$4/"; ls -la "$O/$4"
}
cmp2() { # MODE
  $PY "$L/wincmp.py" tree "one=$O/one-$1" "two=$O/two-$1"
  $PY "$L/exlogcmp.py" "$O/exlog-one-$1.json" "$O/exlog-two-$1.json"
  [ ! -f "$O/one-$1/app.exe" ] || $PY "$L/wincmp.py" pe "one=$O/one-$1/app.exe" "two=$O/two-$1/app.exe" | grep '\*\*' || true
}
one_opt() { bz windows_example C:/o/a opt one-opt; }
two_opt() { bz wx_other_checkout C:/o/b opt two-opt; }
cmp_opt() { cmp2 opt; }
one_dbg() { bz windows_example C:/o/a dbg one-dbg; }
two_dbg() { bz wx_other_checkout C:/o/b dbg two-dbg; }
cmp_dbg() { cmp2 dbg; }

smoke check
section copy copy
section one_opt one_opt
section two_opt two_opt copy
section cmp_opt cmp_opt one_opt two_opt
section one_dbg one_dbg
section two_dbg two_dbg copy
section cmp_dbg cmp_dbg one_dbg two_dbg
finish
