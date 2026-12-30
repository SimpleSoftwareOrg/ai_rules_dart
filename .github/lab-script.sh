#!/usr/bin/env bash
set -euo pipefail

ROOT="$(pwd)"
if [ -d "$ROOT/e2e/android_model_red" ]; then
  RF_DIR="$ROOT"
elif [ -d "$ROOT/rules_flutter/e2e/android_model_red" ]; then
  RF_DIR="$ROOT/rules_flutter"
else
  echo "cannot find e2e/android_model_red under $ROOT"
  exit 1
fi

TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT

WS="$TMPD/rdf_ä_ws/red"
OUT="$TMPD/rdf_ä_out"
mkdir -p "$TMPD/rdf_ä_ws"
cp -r "$RF_DIR/e2e/android_model_red" "$WS"

# Put the fixture jar under a non-ASCII directory inside the ws: path too.
mkdir -p "$WS/localrepo/repo_ä/fixture/ok/1.0"
cp "$WS/localrepo/repo/fixture/ok/1.0/ok-1.0.jar" "$WS/localrepo/repo_ä/fixture/ok/1.0/ok-1.0.jar"

python3 - "$WS" "$RF_DIR" "$(dirname "$RF_DIR")" <<'PY'
import json, os, sys
ws, rf, repo_root = sys.argv[1:]
mod = os.path.join(ws, "MODULE.bazel")
s = open(mod, "r", encoding="utf-8").read()
rf_p = rf.replace("\\", "/")
rd_p = (repo_root + "/rules_dart").replace("\\", "/")
s = s.replace('path = "../.."', f'path = "{rf_p}"')
s = s.replace('path = "../../../rules_dart"', f'path = "{rd_p}"')
open(mod, "w", encoding="utf-8").write(s)

pin = os.path.join(ws, "localrepo", "android_model.json")
m = json.load(open(pin, "r", encoding="utf-8"))
for a in m["artifacts"].values():
    a["urls"] = [u.replace("ws:localrepo/repo/", "ws:localrepo/repo_ä/") for u in a["urls"]]
json.dump(m, open(pin, "w", encoding="utf-8"), indent=2)
PY

echo "=== Test non-ASCII workspace root + non-ASCII ws: path + non-ASCII output root ==="
cd "$WS"
bazel --output_user_root="$OUT" build --repository_cache= --http_connector_attempts=1 @am_fixture_ok_1.0_ok-1.0//:jar @am_file_182590ef9d476abe_ok//:jar
echo "NONASCII_OS_OK"
