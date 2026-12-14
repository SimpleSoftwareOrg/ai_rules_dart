#!/usr/bin/env bash
# Loading and analysis of iOS apps with many plugins, on Linux (nothing is built): repositories, packages, Starlark CPU by function, and what an edit of apple_model.json fetches again.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" R="$HEAD/rules_flutter/e2e"
LA=(--config=linux_analysis -c dbg --nobuild)
B() { local app="$1" cmd="$2"; shift 2; (cd "$R/$app"; bazel --output_base="$RUNNER_TEMP/ob-$app" "$cmd" --repository_cache="$RUNNER_TEMP/rc" --color=no --curses=no "$@"); }
run() { # APP LABEL COMMAND ARGS...: one command with a profile and the Starlark CPU profile
  local app="$1" label="$2" cmd="$3" t0=$SECONDS; shift 3
  B "$app" "$cmd" "$@" --profile="$OUT/$label.json.gz" --starlark_cpu_profile="$OUT/$label.pprof.gz" > "$OUT/$label.log" 2>&1 || { tail -60 "$OUT/$label.log"; return 1; }
  echo "### $label: $((SECONDS - t0)) s; $(grep -E 'packages loaded|Elapsed' "$OUT/$label.log" | tail -2 | tr '\n' ' ')"
}
app() { # APP TARGET: first (everything fetched), then analysis alone in a new server, then no-op
  local a="$1" t="$2"
  run "$a" "$a-first" build "${LA[@]}" "$t"; python3 "$L/phases.py" "$OUT/$a-first.json.gz" 25; python3 "$L/pprof_top.py" "$OUT/$a-first.pprof.gz" 12 ai_rules
  for i in 1 2; do B "$a" shutdown; run "$a" "$a-cold$i" build "${LA[@]}" "$t"; done
  python3 "$L/phases.py" "$OUT/$a-cold2.json.gz" 12; python3 "$L/pprof_top.py" "$OUT/$a-cold2.pprof.gz" 30
  run "$a" "$a-noop" build "${LA[@]}" "$t"
  B "$a" aquery "${LA[@]/--nobuild/}" --output=summary "deps($t)" 2>/dev/null | sed -n 1,40p
  echo "repositories on disk: $(ls "$RUNNER_TEMP/ob-$a/external" | grep -vc '^@')"
}
pods() { app ios_pods //:app; }
spm() { cp -R "$R/ios_pods/linux_analysis" "$R/ios_spm_model/"; grep linux_analysis "$R/ios_pods/.bazelrc" >> "$R/ios_spm_model/.bazelrc"; app ios_spm_model //:app; }
model_edits() { # every edit in the workspace of `pods`, whose server is warm
  for e in none unread_setting unread_checksum frameworks version restore; do
    python3 - "$R/ios_pods/apple_model.json" $e <<'P'
import json, os, shutil, sys
f, e = sys.argv[1:]
if not os.path.exists(f + ".orig"): shutil.copy(f, f + ".orig")
m = json.load(open(f + ".orig")); p = m["pods"]
if e == "unread_setting":
    for x in p.values(): x["build_settings"]["*"]["OPTLAB"] = "1"
if e == "unread_checksum": p["nanopb"]["checksum"] = "0" * 40
if e == "frameworks": p["nanopb"]["frameworks"] = p["nanopb"]["frameworks"] + ["CoreData"]
if e == "version": p["nanopb"]["version"] = "3.30910.1"
if e not in ("none", "restore"): json.dump(m, open(f, "w"), indent=2, sort_keys=True)
else: shutil.copy(f + ".orig", f)
P
    run ios_pods "edit-$e" build "${LA[@]}" //:app || true
    python3 "$L/phases.py" "$OUT/edit-$e.json.gz" 12 | sed -n '/== epository/,/== package/p'
  done
}
matrix() {
  local t; t=$(grep -oE '@deps__[a-z_]+//:all' "$R/ios_plugin_matrix/e2e.yaml" | sort -u | tr '\n' '+' | sed 's/+$//')
  echo "$t"; run ios_plugin_matrix matrix-first query "$t" --output=label_kind; python3 "$L/phases.py" "$OUT/matrix-first.json.gz" 25; python3 "$L/pprof_top.py" "$OUT/matrix-first.pprof.gz" 20
  B ios_plugin_matrix shutdown; run ios_plugin_matrix matrix-cold query "$t"; python3 "$L/phases.py" "$OUT/matrix-cold.json.gz" 8; python3 "$L/pprof_top.py" "$OUT/matrix-cold.pprof.gz" 20
}
section pods pods
section model_edits model_edits pods
section spm spm
section matrix matrix
finish
