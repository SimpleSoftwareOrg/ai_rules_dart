# Helpers shared by the experiments of this lane. Sourced by run.sh.
# setup-bazel names one output base for every workspace: A and B would share it.
sed -i '/output_base/d' ~/.bazelrc
OUT="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$OUT"
SCR="$RUNNER_TEMP/lab"; mkdir -p "$SCR"
export RC="$SCR/repocache"; mkdir -p "$RC"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }

# mk_dart DIR REPO LOCK...: a workspace with one shared hub per lock; REPO is the checkout whose rules are used.
mk_dart() {
  local d="$1" repo="$2" i=0; shift 2; mkdir -p "$d"
  { echo 'module(name = "lab")'
    echo 'bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")'
    echo "local_path_override(module_name = \"ai_rules_dart\", path = \"$repo/rules_dart\")"
    echo 'dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")'
    echo 'use_repo(dart, "dart_toolchains")'
    echo 'register_toolchains("@dart_toolchains//:all")'
    echo 'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")'
  } >"$d/MODULE.bazel"
  for l in "$@"; do
    mkdir -p "$d/h$i"; cp "$l" "$d/h$i/pubspec.lock"; echo 'exports_files(["pubspec.lock"])' >"$d/h$i/BUILD.bazel"
    printf 'pub.from_lock(name = "h%d", isolated = True, lock = "//h%d:pubspec.lock")\nuse_repo(pub, "h%d")\n' $i $i $i >>"$d/MODULE.bazel"
    i=$((i + 1))
  done
  common_files "$d"
}
mk_flutter() {
  local d="$1" repo="$2" lock="$3"; mkdir -p "$d"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "lab")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$repo/rules_flutter")
local_path_override(module_name = "ai_rules_dart", path = "$repo/rules_dart")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "h0", lock = "//:pubspec.lock")
use_repo(flutter, "h0", "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
EOM
  cp "$lock" "$d/pubspec.lock"; common_files "$d"
}
common_files() {
  local d="$1"
  echo 'exports_files(glob(["pubspec.*"]))' >"$d/BUILD.bazel"
  echo 9.3.0 >"$d/.bazelversion"
  cat >"$d/.bazelrc" <<EOM
startup --output_base=$d.ob
common --repository_cache=$RC
common --repo_contents_cache=
common --java_runtime_version=remotejdk_25
common --tool_java_language_version=25
common --tool_java_runtime_version=remotejdk_25
common --noshow_progress
EOM
}
ob() { (cd "$1" && bazel info output_base 2>/dev/null); }

# apart DIR DIR: stops the run when the two sides of an A/B would share a Bazel server
apart() {
  local x y; x=$(ob "$1"); y=$(ob "$2"); say "output bases: $x | $y"
  [ -n "$x" ] && [ -n "$y" ] && [ "$x" != "$y" ] || { say "the sides share an output base"; exit 1; }
}
