#!/usr/bin/env bash
set -uo pipefail

ROOT="${GITHUB_WORKSPACE:-$(pwd)}"
cd "$ROOT"
AGP8="$ROOT/rules_flutter/e2e/android_agp8"
INIT="$ROOT/rules_flutter/flutter/private/android_model/tools/model.init.gradle"
TARGETS="$ROOT/rules_flutter/flutter/private/android_model/targets.bzl"
export JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"
export PATH="$JAVA_HOME/bin:$PATH"
export ANDROID_HOME="${ANDROID_HOME:-/usr/local/lib/android/sdk}"
TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

cp "$INIT" "$TMP/model.init.gradle.orig"
cp "$TARGETS" "$TMP/targets.bzl.orig"

echo "=== 1. MODEL TEST + MUTATIONS (model_test_test_4) ==="
run_model_test() {
  local label="$1" expect="$2"
  local rc=0
  (cd "$ROOT/rules_flutter" && bazel test //flutter/private/android_model/testing:model_test_test_4 --test_output=errors) >"$TMP/mt.out" 2>&1 || rc=$?
  echo "[$label] rc=$rc (expect $expect)"
  if [ "$expect" = "pass" ] && [ "$rc" -ne 0 ]; then tail -n 25 "$TMP/mt.out"; exit 1; fi
  if [ "$expect" = "fail" ] && [ "$rc" -eq 0 ]; then echo "UNEXPECTED PASS for $label"; fi
  if [ "$rc" -ne 0 ]; then grep -E 'FAIL:|Expected|actual|In test' "$TMP/mt.out" | head -n 6 || true; fi
}

run_model_test "baseline model_test_test_4" pass

python3 - "$TARGETS" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'configs = ("runtime",) if p.get("gradle_fallback") else ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")'
assert old in s
p.write_text(s.replace(old, 'configs = ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")', 1))
PY
run_model_test "mut: ignore gradle_fallback" fail
cp "$TMP/targets.bzl.orig" "$TARGETS"

python3 - "$TARGETS" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'configs = ("runtime",) if p.get("gradle_fallback") else ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")'
assert old in s
p.write_text(s.replace(old, 'configs = ("runtime",) if p.get("gradle_fallback") else ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors")', 1))
PY
run_model_test "mut: drop core_library_desugaring on non-fallback (gap check)" fail
cp "$TMP/targets.bzl.orig" "$TARGETS"

python3 - "$TARGETS" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'configs = ("runtime",) if p.get("gradle_fallback") else ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")'
assert old in s
p.write_text(s.replace(old, 'configs = ("runtime",) if p.get("gradle_fallback") else ("runtime", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")', 1))
PY
run_model_test "mut: drop compile on non-fallback" fail
cp "$TMP/targets.bzl.orig" "$TARGETS"

echo "=== 2. PREPARE FIXTURE ARCHIVES ==="
python3 - "$TMP" <<'PY'
import sys, pathlib, zipfile
tmp = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(tmp / "pay-1.0.jar", "w") as z:
    z.writestr("dev/rdf/pay/Marker.txt", "pay")
with zipfile.ZipFile(tmp / "cld-1.0.jar", "w") as z:
    z.writestr("dev/rdf/cld/Marker.txt", "cld")
with zipfile.ZipFile(tmp / "shared-1.0.jar", "w") as z:
    z.writestr("dev/rdf/shared/Marker.txt", "shared")
with zipfile.ZipFile(tmp / "shared2-a.jar", "w") as z:
    z.writestr("dev/rdf/shared2/Marker.txt", "local-stub")
with zipfile.ZipFile(tmp / "shared2-b.jar", "w") as z:
    z.writestr("dev/rdf/shared2/Marker.txt", "maven-real")
with zipfile.ZipFile(tmp / "payaar-1.0.aar", "w") as z:
    z.writestr("AndroidManifest.xml", '<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="dev.rdf.payaar"/>')
    z.writestr("R.txt", "int color pay_color 0x7f010001\n")
PY

reset_agp8() {
  cp "$TMP/model.init.gradle.orig" "$INIT"
  cp "$TMP/targets.bzl.orig" "$TARGETS"
  (cd "$ROOT" && git checkout -- rules_flutter/e2e/android_agp8)
  rm -rf "$AGP8/android/aaa" "$AGP8/android/colors/libs" "$AGP8/android/colors/ivyrepo" "$AGP8/android/app/libs" "$AGP8/android/repo/dev/rdf/shared" "$AGP8/android/repo/dev/rdf/shared2"
}

set_fallback() {
  python3 - "$AGP8/BUILD.bazel" "$1" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'flutter_android_pin(name = "android_pin")'
assert old in s
p.write_text(s.replace(old, f'flutter_android_pin(name = "android_pin", gradle_fallback = [{sys.argv[2]}])', 1))
PY
}

pin_run() {
  local label="$1"
  local rc=0
  (cd "$AGP8" && bazel run //:android_pin) >"$TMP/pin.out" 2>&1 || rc=$?
  echo "[$label] pin rc=$rc"
  grep -E 'rdf:|Could not|flatDir|Ivy|wrote |DETACHED_TOOL_CALL' "$TMP/pin.out" | head -n 25 || true
  if [ "$rc" -ne 0 ] && ! grep -qE 'rdf:|Could not' "$TMP/pin.out"; then tail -n 20 "$TMP/pin.out"; fi
  return "$rc"
}

show_artifact() {
  local needle="$1"
  python3 - "$AGP8/android_model.json" "$needle" <<'PY'
import sys, json, pathlib
m = json.loads(pathlib.Path(sys.argv[1]).read_text())
needle = sys.argv[2]
hits = {k: v for k, v in m["artifacts"].items() if needle in k}
print("artifact hits:", json.dumps(hits, indent=2))
PY
}

cd "$AGP8"
bazel run @rules_flutter//flutter:flutter -- --version >/dev/null

echo "=== CASE 1a: :colors fallback compileOnly flatDir JAR (with maven repo present) ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/libs/pay-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies { compileOnly(":pay:1.0") }
EOF
set_fallback '":colors"'
pin_run "case1a-head" || true
show_artifact "pay"

echo "=== CASE 1b: :colors fallback compileOnly flatDir JAR (NO url repo in :colors) ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/libs/pay-1.0.jar"
cat >"$AGP8/android/colors/build.gradle.kts" <<'EOF'
plugins { id("com.android.library") }
android {
    namespace = "dev.rdf.colors"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}
repositories { flatDir { dirs("libs") } }
dependencies { compileOnly(":pay:1.0") }
EOF
set_fallback '":colors"'
pin_run "case1b-head" || true
show_artifact "pay"

echo "=== CASE 2: :colors fallback compileOnly pattern-only ivy JAR ==="
reset_agp8
mkdir -p "$AGP8/android/colors/ivyrepo/dev.rdf/ip/1.0"
cp "$TMP/pay-1.0.jar" "$AGP8/android/colors/ivyrepo/dev.rdf/ip/1.0/ip-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories {
    ivy {
        artifactPattern("${projectDir}/ivyrepo/[organisation]/[module]/[revision]/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies { compileOnly("dev.rdf:ip:1.0") }
EOF
set_fallback '":colors"'
pin_run "case2-head" || true
show_artifact "ip-1.0"

echo "=== CASE 3: :colors fallback compileOnly flatDir AAR (query ext_r + build) ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/payaar-1.0.aar" "$AGP8/android/colors/libs/payaar-1.0.aar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies { compileOnly(":payaar:1.0@aar") }
EOF
set_fallback '":colors"'
pin_run "case3-head" || true
show_artifact "payaar"
q_rc=0
(cd "$AGP8" && bazel query 'deps(@android_model//:ext_r)' --repo_env=ANDROID_HOME="$ANDROID_HOME" >"$TMP/q3.out" 2>"$TMP/q3.err") || q_rc=$?
echo "[case3-head] query ext_r rc=$q_rc"
if [ "$q_rc" -ne 0 ]; then tail -n 15 "$TMP/q3.err"; fi
grep -i payaar "$TMP/q3.out" && echo "ERROR: ext_r depends on payaar" || echo "OK: ext_r does NOT depend on payaar"
rc=0
(cd "$AGP8" && bazel build @android_model//:ext_r --repo_env=ANDROID_HOME="$ANDROID_HOME" --action_env=JAVA_HOME="$JAVA_HOME" --action_env=PATH="$JAVA_HOME/bin:/usr/bin:/bin") >"$TMP/b3e.out" 2>&1 || rc=$?
echo "[case3-head] bazel build @android_model//:ext_r rc=$rc"
if [ "$rc" -ne 0 ]; then tail -n 25 "$TMP/b3e.out"; fi
rc=0
(cd "$AGP8" && bazel build //:android_apk --repo_env=ANDROID_HOME="$ANDROID_HOME" --action_env=JAVA_HOME="$JAVA_HOME" --action_env=PATH="$JAVA_HOME/bin:/usr/bin:/bin") >"$TMP/b3a.out" 2>&1 || rc=$?
echo "[case3-head] bazel build //:android_apk rc=$rc"
if [ "$rc" -ne 0 ]; then grep -E 'ERROR:|Caused by:|NullPointer|cannot fetch|extractDebugAnnotations|lint-gradle' "$TMP/b3a.out" | head -n 15 || tail -n 20 "$TMP/b3a.out"; fi

# Red mutation: ignore gradle_fallback in used_model_artifacts
python3 - "$TARGETS" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'configs = ("runtime",) if p.get("gradle_fallback") else ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")'
assert old in s
p.write_text(s.replace(old, 'configs = ("runtime", "compile", "annotation_processors", "kapt_processors", "ksp_processors", "core_library_desugaring")', 1))
PY
q_rc=0
(cd "$AGP8" && bazel query 'deps(@android_model//:ext_r)' --repo_env=ANDROID_HOME="$ANDROID_HOME" >"$TMP/q3m.out" 2>"$TMP/q3m.err") || q_rc=$?
echo "[case3-mut] query ext_r rc=$q_rc"
if [ "$q_rc" -ne 0 ]; then tail -n 15 "$TMP/q3m.err"; fi
grep -i payaar "$TMP/q3m.out" && echo "RED OK: mutated ext_r DOES depend on payaar" || echo "ERROR: mutated ext_r did not depend on payaar"
rc=0
(cd "$AGP8" && bazel build @android_model//:ext_r --repo_env=ANDROID_HOME="$ANDROID_HOME" --action_env=JAVA_HOME="$JAVA_HOME" --action_env=PATH="$JAVA_HOME/bin:/usr/bin:/bin") >"$TMP/b3m.out" 2>&1 || rc=$?
echo "[case3-mut-no-fallback-skip] bazel build @android_model//:ext_r rc=$rc"
grep -E 'ERROR:|cannot fetch|NullPointer' "$TMP/b3m.out" | head -n 10 || true
cp "$TMP/targets.bzl.orig" "$TARGETS"

echo "=== CASE 5b: :aaa fallback (ivy no-url, no maven) before :app (maven), same bytes ==="
reset_agp8
mkdir -p "$AGP8/android/aaa/ivyrepo/dev.rdf/shared/1.0" "$AGP8/android/repo/dev/rdf/shared/1.0"
cp "$TMP/shared-1.0.jar" "$AGP8/android/aaa/ivyrepo/dev.rdf/shared/1.0/shared-1.0.jar"
cp "$TMP/shared-1.0.jar" "$AGP8/android/repo/dev/rdf/shared/1.0/shared-1.0.jar"
cat >"$AGP8/android/repo/dev/rdf/shared/1.0/shared-1.0.pom" <<'EOF'
<project><modelVersion>4.0.0</modelVersion><groupId>dev.rdf</groupId><artifactId>shared</artifactId><version>1.0</version></project>
EOF
echo 'include(":aaa")' >>"$AGP8/android/settings.gradle.kts"
cat >"$AGP8/android/aaa/build.gradle.kts" <<'EOF'
plugins { id("com.android.library") }
android {
    namespace = "dev.rdf.aaa"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}
repositories {
    ivy {
        artifactPattern("${projectDir}/ivyrepo/[organisation]/[module]/[revision]/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies { compileOnly("dev.rdf:shared:1.0") }
EOF
cat >>"$AGP8/android/app/build.gradle.kts" <<'EOF'
dependencies {
    implementation(project(":aaa"))
    implementation("dev.rdf:shared:1.0")
}
EOF
set_fallback '":aaa"'
pin_run "case5b-head" || true
show_artifact "shared"
SHARED_REPO="$(cd "$AGP8" && bazel query 'deps(@android_model//:all)' --repo_env=ANDROID_HOME="$ANDROID_HOME" 2>/dev/null | grep -E 'shared.*_jar' | head -n 1 || true)"
echo "shared target sample: $SHARED_REPO"
if [ -n "$SHARED_REPO" ]; then
  rc=0
  (cd "$AGP8" && bazel build "$SHARED_REPO" --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b5b.out" 2>&1 || rc=$?
  echo "[case5b-head] bazel build $SHARED_REPO rc=$rc"
  if [ "$rc" -ne 0 ]; then tail -n 20 "$TMP/b5b.out"; fi
fi

# Red mutation: remove else-if URL replacement
python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'else if (base?.maven && base?.url != null && nonMaven != null && ctx.nonMavenUrls.contains(path))'
assert old in s
p.write_text(s.replace(old, 'else if (false)', 1))
PY
pin_run "case5b-mut-no-replace" || true
show_artifact "shared"

echo "=== CASE 5c: :aaa fallback (ivy no-url) DIFFERENT bytes from :app (maven) ==="
reset_agp8
mkdir -p "$AGP8/android/aaa/ivyrepo/dev.rdf/shared2/1.0" "$AGP8/android/repo/dev/rdf/shared2/1.0"
cp "$TMP/shared2-a.jar" "$AGP8/android/aaa/ivyrepo/dev.rdf/shared2/1.0/shared2-1.0.jar"
cp "$TMP/shared2-b.jar" "$AGP8/android/repo/dev/rdf/shared2/1.0/shared2-1.0.jar"
cat >"$AGP8/android/repo/dev/rdf/shared2/1.0/shared2-1.0.pom" <<'EOF'
<project><modelVersion>4.0.0</modelVersion><groupId>dev.rdf</groupId><artifactId>shared2</artifactId><version>1.0</version></project>
EOF
echo 'include(":aaa")' >>"$AGP8/android/settings.gradle.kts"
cat >"$AGP8/android/aaa/build.gradle.kts" <<'EOF'
plugins { id("com.android.library") }
android {
    namespace = "dev.rdf.aaa"
    compileSdk = 36
    defaultConfig { minSdk = 24 }
}
repositories {
    ivy {
        artifactPattern("${projectDir}/ivyrepo/[organisation]/[module]/[revision]/[artifact]-[revision].[ext]")
        metadataSources { artifact() }
    }
}
dependencies { compileOnly("dev.rdf:shared2:1.0") }
EOF
cat >>"$AGP8/android/app/build.gradle.kts" <<'EOF'
dependencies {
    implementation(project(":aaa"))
    implementation("dev.rdf:shared2:1.0")
}
EOF
set_fallback '":aaa"'
pin_run "case5c-head" || true
show_artifact "shared2"
echo "expected maven sha256:"
sha256sum "$TMP/shared2-b.jar"
echo "local stub sha256:"
sha256sum "$TMP/shared2-a.jar"
SHARED2_REPO="$(cd "$AGP8" && bazel query 'deps(@android_model//:all)' --repo_env=ANDROID_HOME="$ANDROID_HOME" 2>/dev/null | grep -E 'shared2.*_jar' | head -n 1 || true)"
echo "shared2 target sample: $SHARED2_REPO"
if [ -n "$SHARED2_REPO" ]; then
  rc=0
  (cd "$AGP8" && bazel build "$SHARED2_REPO" --repo_env=ANDROID_HOME="$ANDROID_HOME") >"$TMP/b5c.out" 2>&1 || rc=$?
  echo "[case5c-head] bazel build $SHARED2_REPO rc=$rc"
  grep -E 'ERROR:|sha256|cannot fetch|checksum|WARNING:' "$TMP/b5c.out" | head -n 15 || tail -n 20 "$TMP/b5c.out"
fi

echo "=== CASE 7: :colors fallback coreLibraryDesugaring from flatDir ==="
reset_agp8
mkdir -p "$AGP8/android/colors/libs"
cp "$TMP/cld-1.0.jar" "$AGP8/android/colors/libs/cld-1.0.jar"
cat >>"$AGP8/android/colors/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies { coreLibraryDesugaring(":cld:1.0") }
EOF
set_fallback '":colors"'
pin_run "case7-head" || true
show_artifact "cld"

# Red mutation: restore cn != 'coreLibraryDesugaring'
python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'vj[key] = rdfShare(rdfResolve(c1, ctx, false, null, isFallback ? null : cpNonMaven), ctx)'
assert old in s
p.write_text(s.replace(old, "vj[key] = rdfShare(rdfResolve(c1, ctx, false, null, isFallback && cn != 'coreLibraryDesugaring' ? null : cpNonMaven), ctx)", 1))
PY
pin_run "case7-mut-refuse-fallback-cld" || true

echo "=== CASE 8: nonMavenErrors fails BEFORE detached tool resolution ==="
reset_agp8
mkdir -p "$AGP8/android/app/libs"
cp "$TMP/pay-1.0.jar" "$AGP8/android/app/libs/pay-1.0.jar"
cat >>"$AGP8/android/app/build.gradle.kts" <<'EOF'
repositories { flatDir { dirs("libs") } }
dependencies { implementation(":pay:1.0") }
EOF
python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = 'def detached = { String name, List coords, Collection keep = null ->'
assert old in s
p.write_text(s.replace(old, old + '\n    println "DETACHED_TOOL_CALL: ${name}"', 1))
PY
pin_run "case8-head-early-throw" || true

python3 - "$INIT" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = '  if (nonMavenErrors) throw new GradleException("rdf: " + nonMavenErrors.join("\\n  - "))\n  ctx.pruneArtifacts'
assert old in s
p.write_text(s.replace(old, '  ctx.pruneArtifacts', 1))
PY
pin_run "case8-mut-late-throw" || true

reset_agp8
echo "=== DONE ==="
