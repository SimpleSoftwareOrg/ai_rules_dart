# tools A|B: builds //flutter/private/tools targets of both checkouts and copies the executables to $W/a and $W/b.
W="$RUNNER_TEMP/w"; mkdir -p "$W/a" "$W/b"
OUT="$GITHUB_WORKSPACE/optlab-out"
BZ=(--disk_cache="$RUNNER_TEMP/dc")
tools() {
  local side dir t
  for side in a b; do
    dir=$([[ $side == a ]] && echo "$BASE" || echo "$HEAD")
    (cd "$dir/rules_flutter" && bazel build "${BZ[@]}" "${@/#///flutter/private/tools:}" &&
      for t in "$@"; do cp -L "$(bazel cquery "${BZ[@]}" --output=files "//flutter/private/tools:$t" 2>/dev/null | head -1)" "$W/$side/$t"; done)
  done
  ls -la "$W/a" "$W/b"
}
ttest() { (cd "$HEAD/rules_flutter" && bazel test "${BZ[@]}" --output_groups=-dart_analyze,-dart_format --test_output=errors "$@"); }
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
