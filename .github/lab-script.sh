#!/usr/bin/env bash
set -euo pipefail
cd "${GITHUB_WORKSPACE:?}"
repo="$GITHUB_WORKSPACE"
dart="$repo/rules_dart"
release="rules_flutter-v1.16.0"
version="1.16.0"
work="${RUNNER_TEMP:-$PWD/.skew_work}/version_skew"
rm -rf "$work"
mkdir -p "$work"
root="$work/rules_flutter-$version"
printf '\n%s\n' "startup --max_idle_secs=60" >> ~/.bazelrc

archive="$release.tar.gz"
base="https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/$release"
echo "=== downloading $archive and attestation ==="
curl -fsSL -o "$work/$archive" "$base/$archive"
curl -fsSL -o "$work/$archive.intoto.jsonl" "$base/$archive.intoto.jsonl"
sha="$(shasum -a 256 "$work/$archive" | cut -d ' ' -f 1)"
jq -e --arg name "$archive" --arg sha "$sha" \
  '.dsseEnvelope.payload | @base64d | fromjson | any(.subject[]; .name == $name and .digest.sha256 == $sha)' \
  "$work/$archive.intoto.jsonl" >/dev/null
echo "attestation sha256 ok: $sha"
tar -xzf "$work/$archive" -C "$work"
test -f "$root/MODULE.bazel"

echo "=== fetching tag $release ==="
git -C "$repo" fetch -q --depth=1 --no-tags https://github.com/SimpleSoftwareOrg/ai_rules_dart "refs/tags/$release"
commit="$(git -C "$repo" rev-parse --verify "FETCH_HEAD^{commit}")"
for ws in smoke hello_world; do
  rm -rf "${root:?}/e2e/$ws"
  mkdir -p "$root/e2e/$ws"
  GIT_INDEX_FILE="$work/index" git -C "$repo" read-tree "$commit:rules_flutter/e2e/$ws"
  GIT_INDEX_FILE="$work/index" git -C "$repo" checkout-index -a --prefix="$root/e2e/$ws/"
  rm -f "$root/e2e/$ws/.bazelrc.checkout" "$root/e2e/$ws/MODULE.bazel.lock"
done
rm -f "$work/index"

flags=(--lockfile_mode=off "--override_module=ai_rules_dart=$dart")
smoke="$root/e2e/smoke"
hello="$root/e2e/hello_world"

echo "=== smoke: bazel build --nobuild //... ==="
(cd "$smoke" && bazel build "${flags[@]}" --nobuild //...)

echo "=== hello_world: bazel query of the flutter_test targets ==="
list="$work/flutter_tests.txt"
query='tests(attr(generator_function, "^flutter_test$", //...)) except attr(tags, "\bmanual\b", //...)'
(cd "$hello" && bazel query "${flags[@]}" --output=label --output_file="$list" "$query")
echo "hello_world: $(wc -l <"$list" | tr -d ' ') flutter_test targets"

echo "=== hello_world: bazel test of the flutter_test targets ==="
(cd "$hello" && bazel test "${flags[@]}" --test_output=errors --target_pattern_file="$list")

echo "=== cleanup ==="
(cd "$smoke" && bazel shutdown) >/dev/null 2>&1 || true
(cd "$hello" && bazel shutdown) >/dev/null 2>&1 || true
echo "VERSION SKEW OK: rules_flutter $version with rules_dart $(git -C "$repo" rev-parse --short HEAD)"
