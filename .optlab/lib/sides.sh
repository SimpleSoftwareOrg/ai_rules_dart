# One output base per checkout and workspace: setup-bazel puts a single one for all into ~/.bazelrc, and then a switch between $BASE and $HEAD restarts the server.
export REAL_BAZEL="$(command -v bazel)"; mkdir -p "$RUNNER_TEMP/bin"
cat > "$RUNNER_TEMP/bin/bazel" <<'W'
#!/usr/bin/env bash
r=$PWD; while [ "$r" != / ] && [ ! -e "$r/MODULE.bazel" ]; do r=$(dirname "$r"); done
ob="$RUNNER_TEMP/ob-$(printf %s "$r" | md5sum | cut -c1-8)"; printf %s "$r" > "$ob.ws"
exec "$REAL_BAZEL" --output_base="$ob" "$@"
W
chmod +x "$RUNNER_TEMP/bin/bazel"; export PATH="$RUNNER_TEMP/bin:$PATH"
