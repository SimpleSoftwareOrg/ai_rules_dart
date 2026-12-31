#!/usr/bin/env bash
# With Linux and a Mac as execution platforms, the steps that run an SDK's own programs run on that SDK's machine.
# Usage: check_machines.sh BAZEL_FLAG... TARGET
set -euo pipefail
target="${*: -1}"
actions="$(bazel aquery "${@:1:$#-1}" --include_commandline=false \
  "mnemonic('FlutterAssetsTool.*|DartModuleCompiler.*|DartQuietVm|DartPatchSnapshot', deps($target))")"
pairs="$(awk '/^  Target:/ {t = $2} /^  Execution platform:/ {print t, $3}' <<< "$actions" | sort -u)"
echo "$pairs"
for tool in assets_tool module_compiler dart_toolchain; do
  grep -q "darwin-arm64//:$tool .*darwin_arm64" <<< "$pairs" || { echo "no Mac step of $tool found"; exit 1; }
  grep -q "linux-.*//:$tool .*//host:host" <<< "$pairs" || { echo "no Linux step of $tool found"; exit 1; }
done
if grep -E 'darwin-arm64//.*//host:host|linux-.*//.*darwin_arm64' <<< "$pairs"; then
  echo "the steps above run on a machine that cannot run their programs"
  exit 1
fi
echo "every SDK program runs on its own machine"
