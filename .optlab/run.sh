#!/usr/bin/env bash
# L7 r8-aot: R8 in a fresh JVM (the first request of a worker; every release build of a CI job) with a JDK 25 AOT cache trained
# on another app's R8 run (e2e/android_template), measured on e2e/android_plugins, against today's flags and C1 only (#800).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\ncommon --remote_download_outputs=all\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/setup.sh"; source "$L/sides.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1200

check() { python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/aotflags.py"; }
params() { # WORKSPACE NAME: build its release app, keep R8's parameter file as /tmp/NAME.tpl and the exec root as /tmp/exec-NAME
  cd "$BASE/rules_flutter/e2e/$1"; local t=$SECONDS
  last 3 bazel build -c opt --materialize_param_files --profile="$O/$2.json.gz" "$3" @android_model//:tool_deploy.jar
  echo "$1: release build $((SECONDS - t)) s"; python3 "$L/prof.py" "$O/$2.json.gz" | grep -E "RdfR8|RdfL8|^\| mnemonic|^\|---"
  local OB XR P; OB=$(bazel info output_base 2> /dev/null); XR=$(bazel info -c opt execution_root 2> /dev/null)
  [ "$2" = train ] || cp "$XR/$(bazel cquery -c opt --output=files @android_model//:tool_deploy.jar 2> /dev/null)" /tmp/A.jar
  ls -d "$OB"/external/*remotejdk*25*/bin/java | head -1 > /tmp/java; bazel shutdown
  mkdir -p "/tmp/exec-$2"; for f in "$XR"/*; do ln -sfn "$f" "/tmp/exec-$2/"; done; rm -f "/tmp/exec-$2/external"; ln -sfn "$OB/external" "/tmp/exec-$2/external"
  cd "/tmp/exec-$2"; P=$(grep -lx r8 $(find bazel-out/ -name "*.params" -size -3000k) | head -1); [ -n "$P" ] || { echo "no R8 parameter file"; exit 1; }
  awk 'p{k=split($0,a,"/"); $0="/tmp/o/@SIDE@/"NR"-"a[k]; p=0} /^--out/{p=1} {print}' "$P" > "/tmp/$2.tpl"; echo "$P: $(wc -l < "/tmp/$2.tpl") lines, $(grep -c "^--out" "/tmp/$2.tpl") outputs"
}
train() { params android_template train //:android_release_apk; }
target() { params android_plugins target //:app_release_apk; }
measure() { "$(cat /tmp/java)" -version 2>&1 | head -2; python3 "$L/aotflags.py" "$(cat /tmp/java)" /tmp/A.jar 5; }

smoke check
section train train
section target target
section measure measure train target
finish
