#!/usr/bin/env bash
set -euo pipefail

REPO="${GITHUB_WORKSPACE:-$(pwd)}"
if [ ! -d "$REPO/rules_flutter" ]; then
  REPO="$(cd .. && pwd)"
fi
TMP_BASE="$(mktemp -d)"
BAZEL_STARTUP=(--host_jvm_args=-Xmx1000m)
BAZEL_FLAGS=(--jobs=3 --local_resources=memory=3500)
WS_DIRS=()

cleanup() {
  for d in "${WS_DIRS[@]:-}"; do
    if [ -n "$d" ] && [ -d "$d" ]; then
      (cd "$d" && bazel shutdown >/dev/null 2>&1 || true)
    fi
  done
  (cd "$REPO/rules_flutter" && bazel shutdown >/dev/null 2>&1 || true)
  rm -rf "$TMP_BASE"
}
trap cleanup EXIT

echo "=== OS / BAZEL ==="
uname -a
git -C "$REPO" rev-parse HEAD
bazel --version

# 1. Helper that builds a probe workspace and fetches ws: and local_file artifacts.
run_ws_probe() {
  local label="$1"
  local ws_dir="$2"
  local out_root="$3"
  local rel_repo="$4"
  local rel_emoji="$5"
  local use_fake_no_py="$6"
  local extra_json="$7"
  local extra_repos="$8"
  local build_targets="$9"

  mkdir -p "$ws_dir/$rel_repo/fixture/ok/1.0" "$ws_dir/$rel_emoji/fixture/em/1.0" "$ws_dir/libs" "$out_root"
  cp "$REPO/rules_flutter/e2e/android_model_red/localrepo/libs/ok.jar" "$ws_dir/$rel_repo/fixture/ok/1.0/ok-1.0.jar"
  cp "$REPO/rules_flutter/e2e/android_model_red/localrepo/libs/ok.jar" "$ws_dir/$rel_emoji/fixture/em/1.0/em-1.0.jar"
  cp "$REPO/rules_flutter/e2e/android_model_red/localrepo/libs/ok.jar" "$ws_dir/libs/zähler (1) #.jar"
  cp "$REPO/rules_flutter/.bazelversion" "$ws_dir/.bazelversion"
  touch "$ws_dir/BUILD.bazel"

  local rf_path="$REPO/rules_flutter"
  local rd_path="$REPO/rules_dart"
  local sha="182590ef9d476abe8557b7decd67a9c2d888102f1b38cf32c324a31187ac5586"

  cat > "$ws_dir/inspect.bzl" <<'EOF'
def _impl(ctx):
    ws = str(ctx.workspace_root)
    here = str(ctx.path("."))
    print("INSPECT_WS_LEN=%d" % len(ws))
    print("INSPECT_WS_NONASCII=%s" % str([hash(c) for c in ws.elems() if hash(c) > 127 or hash(c) < 0]))
    print("INSPECT_HERE_NONASCII=%s" % str([hash(c) for c in here.elems() if hash(c) > 127 or hash(c) < 0]))
    ctx.file("BUILD.bazel", "exports_files([])\n")
inspect_repo = repository_rule(implementation = _impl)
EOF

  cat > "$ws_dir/MODULE.bazel" <<EOF
module(name = "probe")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$rf_path")
local_path_override(module_name = "ai_rules_dart", path = "$rd_path")
inspect_repo = use_repo_rule("//:inspect.bzl", "inspect_repo")
inspect_repo(name = "insp")
android_model = use_extension("@rules_flutter//flutter:android.bzl", "android_model")
android_model.pin(name = "m", model = "//:android_model.json")
use_repo(android_model, "m", "am_fixture_ok_1.0_ok-1.0", "am_fixture_em_1.0_em-1.0", "am_file_182590ef9d476abe_z__hler__1___"$extra_repos)
EOF

  cat > "$ws_dir/android_model.json" <<EOF
{
  "schema": 4,
  "artifacts": {
    "fixture/ok/1.0/ok-1.0.jar": {
      "coordinate": "fixture:ok:1.0",
      "sha256": "$sha",
      "size": 50,
      "urls": ["ws:$rel_repo/fixture/ok/1.0/ok-1.0.jar"]
    },
    "fixture/em/1.0/em-1.0.jar": {
      "coordinate": "fixture:em:1.0",
      "sha256": "$sha",
      "size": 50,
      "urls": ["ws:$rel_emoji/fixture/em/1.0/em-1.0.jar"]
    },
    "file/182590ef9d476abe/zähler (1) #.jar": {
      "coordinate": "libs/zähler (1) #.jar",
      "sha256": "$sha",
      "size": 50,
      "urls": ["ws:libs/zähler (1) #.jar"]
    }$extra_json
  }
}
EOF

  WS_DIRS+=("$ws_dir")
  echo "=== PROBE: $label ==="
  local path_val="$PATH"
  local py_log=""
  if [ "$use_fake_no_py" = "yes" ]; then
    local stub_dir="$TMP_BASE/nopy_$label"
    mkdir -p "$stub_dir"
    py_log="$TMP_BASE/py_calls_$label.log"
    : > "$py_log"
    cat > "$stub_dir/python3" <<EOF
#!/usr/bin/env bash
echo "CALLED python3 \$*" >> "$py_log"
echo "py3 boom" >&2
exit 7
EOF
    cat > "$stub_dir/python" <<EOF
#!/usr/bin/env bash
echo "CALLED python \$*" >> "$py_log"
echo "py boom" >&2
exit 7
EOF
    chmod +x "$stub_dir/python3" "$stub_dir/python"
    path_val="$stub_dir:$PATH"
  fi

  set +e
  (cd "$ws_dir" && PATH="$path_val" bazel --output_user_root="$out_root" "${BAZEL_STARTUP[@]}" build "${BAZEL_FLAGS[@]}" --nobuild_runfile_links @insp//:BUILD.bazel $build_targets)
  local rc=$?
  set -e
  echo "RC_$label=$rc"
  if [ -n "$py_log" ]; then
    echo "PY_CALL_COUNT_$label=$(wc -l < "$py_log")"
    cat "$py_log"
  fi
  (cd "$ws_dir" && bazel --output_user_root="$out_root" shutdown >/dev/null 2>&1 || true)
}

# Probe 1: Non-ASCII workspace root + non-ASCII ws: path (ä, é, space, #, %) + emoji + non-ASCII output_user_root, with failing python stubs
run_ws_probe "NONASCII_ALL" \
  "$TMP_BASE/rdf_ä_ws" \
  "$TMP_BASE/rdf_ö_out" \
  "repo_é (1) #%" \
  "repo_🚀" \
  "yes" \
  "" \
  "" \
  "@am_fixture_ok_1.0_ok-1.0//:jar @am_fixture_em_1.0_em-1.0//:jar @am_file_182590ef9d476abe_z__hler__1___//:jar"

# Probe 2: ASCII workspace root + non-ASCII ws: path (old finding 1)
run_ws_probe "ASCII_ROOT_NONASCII_REL" \
  "$TMP_BASE/rdf_ascii_ws" \
  "$TMP_BASE/rdf_ascii_out" \
  "repo_é" \
  "repo_🚀" \
  "yes" \
  "" \
  "" \
  "@am_fixture_ok_1.0_ok-1.0//:jar @am_fixture_em_1.0_em-1.0//:jar @am_file_182590ef9d476abe_z__hler__1___//:jar"

# Probe 3: HTTPS-only artifact on non-ASCII workspace root with failing python stubs (old finding 2)
HTTPS_WS="$TMP_BASE/rdf_ä_https"
HTTPS_OUT="$TMP_BASE/rdf_https_out"
mkdir -p "$HTTPS_WS" "$HTTPS_OUT"
cp "$REPO/rules_flutter/.bazelversion" "$HTTPS_WS/.bazelversion"
touch "$HTTPS_WS/BUILD.bazel"
cat > "$HTTPS_WS/MODULE.bazel" <<EOF
module(name = "probe_https")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$REPO/rules_flutter")
local_path_override(module_name = "ai_rules_dart", path = "$REPO/rules_dart")
android_model = use_extension("@rules_flutter//flutter:android.bzl", "android_model")
android_model.pin(name = "m", model = "//:android_model.json")
use_repo(android_model, "m", "am_org_jspecify_jspecify_1.0.0_jspecify-1.0.0")
EOF
cat > "$HTTPS_WS/android_model.json" <<'EOF'
{
  "schema": 4,
  "artifacts": {
    "org/jspecify/jspecify/1.0.0/jspecify-1.0.0.jar": {
      "coordinate": "org.jspecify:jspecify:1.0.0",
      "sha256": "182590ef9d476abe8557b7decd67a9c2d888102f1b38cf32c324a31187ac5586",
      "size": 50,
      "urls": ["https://repo.maven.apache.org/maven2/org/jspecify/jspecify/1.0.0/jspecify-1.0.0.jar"]
    }
  }
}
EOF
WS_DIRS+=("$HTTPS_WS")
echo "=== PROBE: HTTPS_NO_PY ==="
set +e
(cd "$HTTPS_WS" && PATH="$TMP_BASE/nopy_NONASCII_ALL:$PATH" bazel --output_user_root="$HTTPS_OUT" "${BAZEL_STARTUP[@]}" query '@am_org_jspecify_jspecify_1.0.0_jspecify-1.0.0//:all')
echo "RC_HTTPS_NO_PY=$?"
echo "PY_CALL_COUNT_HTTPS=$(wc -l < "$TMP_BASE/py_calls_NONASCII_ALL.log")"
set -e
(cd "$HTTPS_WS" && bazel --output_user_root="$HTTPS_OUT" shutdown >/dev/null 2>&1 || true)

# Probe 4: Check git fetch behavior with percent-encoded non-ASCII file:// URL
echo "=== PROBE: GIT_FILE_URL ==="
GIT_REPO="$TMP_BASE/rdf_ä_git"
mkdir -p "$GIT_REPO"
(
  cd "$GIT_REPO"
  git init -q
  git config user.email "test@example.com"
  git config user.name "test"
  echo hi > a.txt
  git add a.txt
  git commit -qm init
)
GIT_BARE="$TMP_BASE/git_bare_test"
mkdir -p "$GIT_BARE"
ENC_GIT_URL="file://$TMP_BASE/rdf_%C3%A4_git"
set +e
git clone --bare "$ENC_GIT_URL" "$GIT_BARE/enc" 2>&1
echo "RC_GIT_ENC=$?"
git clone --bare "file://$GIT_REPO" "$GIT_BARE/raw" 2>&1
echo "RC_GIT_RAW=$?"
set -e

# Probe 5: Red-without-guard for maven_urls_test non-ASCII assertions
echo "=== PROBE: RED_WITHOUT_GUARD ==="
MAVEN_BZL="$REPO/rules_flutter/flutter/private/android_model/maven.bzl"
cp "$MAVEN_BZL" "$TMP_BASE/maven.bzl.orig"
python3 - "$MAVEN_BZL" <<'PY'
import sys
p = sys.argv[1]
s = open(p, "r", encoding="utf-8").read()
old = """            code = hash(ch)
            if code < 0 or code > 255:
                fail("file_url: cannot percent-encode character %r (code %d) in %r" % (ch, code, path))
            out.append("%" + _HEX[(code >> 4) & 0xF] + _HEX[code & 0xF])"""
new = """            code = hash(ch)
            if code < 0 or code > 255:
                fail("file_url: cannot percent-encode character %r (code %d) in %r" % (ch, code, path))
            if code > 127:
                out.append(ch)
            else:
                out.append("%" + _HEX[(code >> 4) & 0xF] + _HEX[code & 0xF])"""
assert old in s, "target snippet not found"
open(p, "w", encoding="utf-8").write(s.replace(old, new, 1))
PY
set +e
(cd "$REPO/rules_flutter" && bazel "${BAZEL_STARTUP[@]}" test "${BAZEL_FLAGS[@]}" --nocache_test_results --test_output=errors //flutter/tests:maven_urls_test)
echo "RC_RED_NONASCII=$?"
set -e
cp "$TMP_BASE/maven.bzl.orig" "$MAVEN_BZL"

# Probe 6: Real Gradle check for rdfBuildFileLocation (nested parens, Groovy closure +, >20 lines, exactly 20 lines)
echo "=== PROBE: GRADLE_FILETREE (already ran in 52767941701) ==="
if false; then
  GDIR="$TMP_BASE/gprobe"
  mkdir -p "$GDIR/app/libs" "$GDIR/app/other" "$GDIR/gvy/libs" "$GDIR/gvy/other" "$GDIR/twenty/libs" "$GDIR/many/libs"
  cat > "$GDIR/settings.gradle.kts" <<'EOF'
rootProject.name = "gprobe"
include(":app", ":gvy", ":twenty", ":many")
EOF
  cat > "$GDIR/build.gradle.kts" <<'EOF'
EOF
  cat > "$GDIR/app/build.gradle.kts" <<'EOF'
plugins { `java-library` }
dependencies {
  implementation(fileTree("libs").matching { include("*.jar") })
  implementation(fileTree("libs") + fileTree("other"))
  implementation(fileTree(mapOf("dir" to "libs")) + fileTree("other"))
  implementation(fileTree("libs").filter { it.name.endsWith(".jar") })
  implementation(files { file("libs").listFiles() })
}
EOF
  cat > "$GDIR/gvy/build.gradle" <<'EOF'
plugins { id 'java-library' }
dependencies {
  implementation(fileTree('libs') { include '*.jar' } + fileTree('other'))
}
EOF
  {
    echo "plugins { \`java-library\` }"
    echo "dependencies {"
    for i in $(seq 1 19); do
      echo "  // fileTree note $i"
    done
    echo "  implementation(fileTree(mapOf(\"dir\" to \"libs\")) + fileTree(\"other\"))"
    echo "}"
  } > "$GDIR/twenty/build.gradle.kts"
  {
    echo "plugins { \`java-library\` }"
    echo "dependencies {"
    for i in $(seq 1 22); do
      echo "  // fileTree note $i"
    done
    echo "  implementation(fileTree(mapOf(\"dir\" to \"libs\")) + fileTree(\"other\"))"
    echo "}"
  } > "$GDIR/many/build.gradle.kts"
  cat > "$GDIR/run.init.gradle" <<EOF
def initText = new File("$REPO/rules_flutter/flutter/private/android_model/tools/model.init.gradle").getText('UTF-8')
def m = initText =~ /(?s)def rdfBuildFileLocation\(File buildFile, Map roots, boolean findFileTree\) \{.*?\n\}/
assert m.find()
def gs = new GroovyShell()
def scriptText = initText.replaceAll(/(?m)^gradle\.projectsEvaluated.*/, '// skip')
println "EXTRACTED_FN=" + m.group(0)
def binding = new Binding()
binding.setVariable('rdfRel', { f, roots -> 'app:' + new File("$GDIR").toPath().relativize(f.toPath()).toString().replace('\\\\', '/') })
binding.setVariable('rdfTry', { c -> try { c() } catch (Throwable e) { null } })
def sh = new GroovyShell(binding)
def fn = sh.evaluate(m.group(0) + "\nreturn { a, b, c -> rdfBuildFileLocation(a, b, c) }")
['app/build.gradle.kts', 'gvy/build.gradle', 'twenty/build.gradle.kts', 'many/build.gradle.kts'].each { rel ->
  println "LOC " + rel + " => " + fn(new File("$GDIR", rel), [:], true)
}
println "LOC_FALSE => " + fn(new File("$GDIR", 'app/build.gradle.kts'), [:], false)
println "HAS_OLD_CALL_TREE=" + initText.contains("rdfBuildFileLocation(buildFile, roots, kind == 'tree')")
println "HAS_OLD_CALL_ROOT=" + initText.contains("rdfBuildFileLocation(it, roots, true)")
EOF
  gradle -q --no-daemon -I "$GDIR/run.init.gradle" -p "$GDIR" help || true
else
  echo "GRADLE_NOT_FOUND"
fi
