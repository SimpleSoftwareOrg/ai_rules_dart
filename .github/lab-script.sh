#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
ROOT="$(pwd)"
export JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"

restore() {
  git checkout -- \
    flutter/private/android_model/tools/PinCheck.java \
    flutter/private/android_model/extension.bzl \
    flutter/private/android_model/maven.bzl \
    flutter/private/android_model/maven_artifact.bzl \
    flutter/private/android_model/targets.bzl \
    flutter/private/android_model/tools/model.init.gradle \
    e2e/android_model_red/shared \
    e2e/android_model_red/above \
    e2e/android_agp8/android_model.json \
    e2e/android_agp8/android/app/sdk/release/vendor.jar 2>/dev/null || true
  rm -f e2e/android_model_red/shared/libs/bin/added.jar \
        e2e/android_model_red/above/android/app/libs/added.aar
}
trap restore EXIT

run_expect_fail() {
  local label="$1"; shift
  echo "--- RED CHECK: $label ---"
  set +e
  "$@" 2>&1 | tail -n 15
  local rc="${PIPESTATUS[0]}"
  set -e
  echo "RC[$label]=$rc"
  restore
}

# 1. PinCheck.java: remove TreeSet dedup
python3 - <<'PY'
p = 'flutter/private/android_model/tools/PinCheck.java'
s = open(p).read()
s2 = s.replace(
    'java.util.SortedSet<String> files = new java.util.TreeSet<>();',
    'List<String> files = new ArrayList<>();',
    1
).replace(
    '      MessageDigest md = MessageDigest.getInstance("SHA-256");',
    '      java.util.Collections.sort(files);\n      MessageDigest md = MessageDigest.getInstance("SHA-256");',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
run_expect_fail "PinCheck_dedup" bazel test --test_output=errors //flutter/private/android_model/testing:pin_check_test

# 2. PinCheck.java: stop allowing bin/out in listed() for jar dirs
python3 - <<'PY'
p = 'flutter/private/android_model/tools/PinCheck.java'
s = open(p).read()
s2 = s.replace('!jars && (parts[i].equals("bin") || parts[i].equals("out"))', '(parts[i].equals("bin") || parts[i].equals("out"))', 1)
assert s2 != s
open(p, 'w').write(s2)
PY
run_expect_fail "PinCheck_listed_bin_out" bazel test --test_output=errors //flutter/private/android_model/testing:pin_check_test

# 3. PinCheck.java: drop --jar-dir handling
python3 - <<'PY'
p = 'flutter/private/android_model/tools/PinCheck.java'
s = open(p).read()
s2 = s.replace('dirs.addAll(a.all("--jar-dir"));', '// removed', 1)
assert s2 != s
open(p, 'w').write(s2)
PY
run_expect_fail "PinCheck_jar_dir" bazel test --test_output=errors //flutter/private/android_model/testing:pin_check_test

# 4. extension.bzl: revert merge_android_model_artifacts to overwrite existing[key]
python3 - <<'PY'
p = 'flutter/private/android_model/extension.bzl'
s = open(p).read()
s2 = s.replace(
'''        if not known:
            existing[key] = a
            added.append(key)''',
'''        existing[key] = a
        added.append(key)''',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
run_expect_fail "model_two_pins" bazel test --test_output=errors //flutter/private/android_model/testing:model_test

# 5. extension.bzl: drop artifact urls from pub_git_plan
python3 - <<'PY'
p = 'flutter/private/android_model/extension.bzl'
s = open(p).read()
s2 = s.replace(
'''    for a in model.get("artifacts", {}).values():
        for url in a.get("urls") or []:
            add_ref(url)''',
'''    pass''',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
run_expect_fail "model_pub_git_plan" bazel test --test_output=errors //flutter/private/android_model/testing:model_test

# 6. maven.bzl: drop escaping in file_url
python3 - <<'PY'
p = 'flutter/private/android_model/maven.bzl'
s = open(p).read()
s2 = s.replace(
'''    for char, escaped in [("%", "%25"), (" ", "%20"), ("#", "%23"), ("?", "%3F")]:
        path = path.replace(char, escaped)''',
'''    pass''',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
run_expect_fail "maven_file_url_escape" bazel test --test_output=errors //flutter/tests:maven_urls_test

# 7. maven_artifact.bzl: bypass symlink (direct file_url on path)
python3 - <<'PY'
p = 'flutter/private/android_model/maven_artifact.bzl'
s = open(p).read()
s2 = s.replace(
'''        if path.exists:
            ctx.symlink(path, "local_file")
        urls = [file_url(str(ctx.path(".")) + "/local_file")]''',
'''        urls = [file_url(str(path))]''',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
run_expect_fail "localrepo_nonascii_without_symlink" bash -c 'cd e2e/android_model_red && bazel build --repository_cache= @am_file_182590ef9d476abe_z__hler__1___//:jar'

# 8. maven_artifact.bzl: drop LFS check
python3 - <<'PY'
p = 'flutter/private/android_model/maven_artifact.bzl'
s = open(p).read()
s2 = s.replace('elif ctx.read(path, watch = "no").startswith("version https://git-lfs"):', 'elif False:', 1)
assert s2 != s
open(p, 'w').write(s2)
PY
echo "--- RED CHECK: localrepo_lfs_message ---"
set +e
(cd e2e/android_model_red && bazel build --repository_cache= @am_file_182590ef9d476abe_pointer//:jar) 2>&1 | tail -n 10
echo "RC[localrepo_lfs_message]=${PIPESTATUS[0]}"
set -e
restore

# 9. targets.bzl: use full _PIN_DIR_EXCLUDES (excludes bin/ and out/) for jar_dirs
python3 - <<'PY'
p = 'flutter/private/android_model/targets.bzl'
s = open(p).read()
s2 = s.replace('_PIN_DIR_EXCLUDES[:3]', '_PIN_DIR_EXCLUDES', 1)
assert s2 != s
open(p, 'w').write(s2)
PY
mkdir -p e2e/android_model_red/shared/libs/bin
printf 'not a jar\n' > e2e/android_model_red/shared/libs/bin/added.jar
printf 'not an aar\n' > e2e/android_model_red/above/android/app/libs/added.aar
echo "--- RED CHECK: above_bin_exclude ---"
set +e
(cd e2e/android_model_red && bazel build //above:app_pin_check) 2>&1 | tail -n 15
echo "RC[above_bin_exclude]=${PIPESTATUS[0]}"
set -e
restore

# 10. targets.bzl: drop old-pin hint on file dependency
python3 - <<'PY'
p = 'flutter/private/android_model/targets.bzl'
s = open(p).read()
s2 = s.replace(
'''                again = "" if e[1].endswith(")") else " (the pin was written before these rules took such files; pin again)"''',
'''                again = ""''',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
echo "--- RED CHECK: unsupported_old_pin_hint ---"
set +e
(cd e2e/android_model_red && bazel build --nobuild //unsupported:app) 2>&1 | grep "file dependency"
echo "RC[unsupported_old_pin_hint]=${PIPESTATUS[0]}"
set -e
restore

# 11. model.init.gradle: revert localFiles to first-only (repro old finding 1)
python3 - <<'PY'
p = 'flutter/private/android_model/tools/model.init.gradle'
s = open(p).read()
s2 = s.replace(
    'ctx.localFiles.computeIfAbsent(key, { [] as Set }) << f',
    'if (!ctx.localFiles.containsKey(key)) ctx.localFiles[key] = [f] as Set',
    1
)
assert s2 != s
open(p, 'w').write(s2)
PY
echo "--- RED CHECK: twin_vendor_first_only ---"
(cd e2e/android_agp8 && bazel run @rules_flutter//flutter:flutter -- --version >/dev/null && bazel run //:android_pin)
printf 'another library\n' > e2e/android_agp8/android/app/sdk/release/vendor.jar
set +e
(cd e2e/android_agp8 && bazel build //:android_pin_check) 2>&1 | tail -n 15
echo "RC[twin_vendor_first_only]=${PIPESTATUS[0]}"
set -e
restore

echo "=== RED CHECKS DONE ==="
