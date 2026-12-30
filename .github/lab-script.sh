#!/usr/bin/env bash
set +e
set -uo pipefail

# Independent review probes for #1972 at e2a0e68badebbdff5200e0846710178ab02ab192.
REPO_ROOT="$(git rev-parse --show-toplevel)"
WORK="$(mktemp -d)"
BASE_WT=""
TG=""
TG_OLD=""
TG_SKEW=""
MUT_WT=""

BAZEL_BIN="${BAZEL:-bazel}"
SFLAGS=(--max_idle_secs=300 --host_jvm_args=-Xmx1000m)
BFLAGS=(--jobs=3 --local_resources=memory=3500)

cleanup() {
  for d in "$TG" "$TG_OLD" "$TG_SKEW" "$MUT_WT/rules_flutter" "$REPO_ROOT/rules_flutter"; do
    if [ -n "$d" ] && [ -d "$d" ]; then
      (cd "$d" && "${BAZEL_BIN:?}" shutdown >/dev/null 2>&1 || true)
    fi
  done
  if [ -n "$BASE_WT" ] && [ -d "$BASE_WT" ]; then
    git -C "$REPO_ROOT" worktree remove --force "$BASE_WT" >/dev/null 2>&1 || true
  fi
  if [ -n "$MUT_WT" ] && [ -d "$MUT_WT" ]; then
    git -C "$REPO_ROOT" worktree remove --force "$MUT_WT" >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

section() {
  printf '\n========== %s ==========\n' "$1"
}

section "0. Environment"
git -C "$REPO_ROOT" rev-parse HEAD
command -v "$BAZEL_BIN" || true
"$BAZEL_BIN" --version || true

# Copy test_group into WORK with local_path_override pointing to REPO_ROOT.
make_tg_copy() {
  local dest="$1"
  local rf_path="$2"
  local rd_path="$3"
  mkdir -p "$dest"
  cp -a "$REPO_ROOT/rules_flutter/e2e/test_group/." "$dest/"
  rm -f "$dest/MODULE.bazel.lock"
  python3 - "$dest/MODULE.bazel" "$rf_path" "$rd_path" <<'PY'
import sys, re
p, rf, rd = sys.argv[1:]
txt = open(p).read()
txt = re.sub(
    r'(local_path_override\(\s*module_name = "ai_rules_flutter",\s*path = ")[^"]*(")',
    r'\1' + rf + r'\2',
    txt,
)
txt = re.sub(
    r'(local_path_override\(\s*module_name = "ai_rules_dart",\s*path = ")[^"]*(")',
    r'\1' + rd + r'\2',
    txt,
)
open(p, 'w').write(txt)
PY
}

TG="$WORK/tg"
make_tg_copy "$TG" "$REPO_ROOT/rules_flutter" "$REPO_ROOT/rules_dart"

# Add extra probe targets to TG/modes/BUILD.bazel for .texts, .env, 3-build, and no-env-define tests.
cat >> "$TG/modes/BUILD.bazel" <<'BZL'

# --- Independent review probes ---

# Probe A: identical .koutline and .kmod, different .texts (same-length comment).
genrule(
    name = "flavor_comment_dart",
    outs = ["lib/flavor_comment.dart"],
    cmd = select({
        ":flavor_alt_setting": "printf \"String flavorComment() => 'same'; // alt \\n\" > $@",
        "//conditions:default": "printf \"String flavorComment() => 'same'; // main\\n\" > $@",
    }),
)

flutter_library(
    name = "flavor_comment",
    package_name = "test_group_modes",
    srcs = ["lib/flavor_comment.dart"],
)

flavor_library(
    name = "flavor_comment_alt",
    flavor = "alt",
    library = ":flavor_comment",
)

flutter_application(
    name = "flavor_app_comment",
    package_name = "test_group_modes",
    defines = ["A=1"],
    main = "lib/flavor_app_comment.dart",
    tags = ["manual"],
    deps = [
        ":flavor_comment",
        ":flavor_comment_alt",
        "@deps//:flutter",
    ],
)

# Probe B: identical .koutline and .kmod (Wait: verify!), different .env (read: {} vs {"A": null}).
genrule(
    name = "flavor_env_dart",
    outs = ["lib/flavor_env.dart"],
    cmd = select({
        ":flavor_alt_setting": "printf \"String flavorEnv() => const String.fromEnvironment('A', defaultValue: 'same');\\n\" > $@",
        "//conditions:default": "printf \"String flavorEnv() => 'same';\\n\" > $@",
    }),
)

flutter_library(
    name = "flavor_env",
    package_name = "test_group_modes",
    srcs = ["lib/flavor_env.dart"],
)

flavor_library(
    name = "flavor_env_alt",
    flavor = "alt",
    library = ":flavor_env",
)

flutter_application(
    name = "flavor_app_env",
    package_name = "test_group_modes",
    defines = ["A=from_app"],
    main = "lib/flavor_app_env.dart",
    tags = ["manual"],
    deps = [
        ":flavor_env",
        ":flavor_env_alt",
        "@deps//:flutter",
    ],
)

flutter_application(
    name = "flavor_app_env_rev",
    package_name = "test_group_modes",
    defines = ["A=from_app"],
    main = "lib/flavor_app_env.dart",
    tags = ["manual"],
    deps = [
        ":flavor_env_alt",
        ":flavor_env",
        "@deps//:flutter",
    ],
)

# Probe C: 3 builds (main, alt, third)
config_setting(
    name = "flavor_third_setting",
    flag_values = {":flavor": "third"},
)

genrule(
    name = "flavor_tri_diff_dart",
    outs = ["lib/flavor_tri_diff.dart"],
    cmd = select({
        ":flavor_third_setting": "echo \"String flavorTriDiff() => 'third';\" > $@",
        ":flavor_alt_setting": "echo \"String flavorTriDiff() => 'same';\" > $@",
        "//conditions:default": "echo \"String flavorTriDiff() => 'same';\" > $@",
    }),
)

flutter_library(
    name = "flavor_tri_diff",
    package_name = "test_group_modes",
    srcs = ["lib/flavor_tri_diff.dart"],
)

flavor_library(
    name = "flavor_tri_diff_alt",
    flavor = "alt",
    library = ":flavor_tri_diff",
)

flavor_library(
    name = "flavor_tri_diff_third",
    flavor = "third",
    library = ":flavor_tri_diff",
)

flutter_application(
    name = "flavor_app_tri_diff",
    package_name = "test_group_modes",
    defines = ["A=1"],
    main = "lib/flavor_app_tri_diff.dart",
    tags = ["manual"],
    deps = [
        ":flavor_tri_diff",
        ":flavor_tri_diff_alt",
        ":flavor_tri_diff_third",
        "@deps//:flutter",
    ],
)

flavor_library(
    name = "flavor_same_third",
    flavor = "third",
    library = ":flavor_same",
)

flutter_application(
    name = "flavor_app_tri_same",
    package_name = "test_group_modes",
    defines = ["A=1"],
    main = "lib/flavor_app_same.dart",
    tags = ["manual"],
    deps = [
        ":flavor_same",
        ":flavor_same_alt",
        ":flavor_same_third",
        "@deps//:flutter",
    ],
)

# Probe D: single build with spaces in target name? (Bazel allows spaces in some contexts? Skip if illegal; test slash in name)
flutter_library(
    name = "dir/slash_lib",
    package_name = "test_group_modes",
    srcs = ["lib/flavor_same.dart"],
)

flavor_library(
    name = "dir/slash_lib_alt",
    flavor = "alt",
    library = ":dir/slash_lib",
)

genrule(
    name = "slash_body_dart",
    outs = ["lib/slash_body.dart"],
    cmd = select({
        ":flavor_alt_setting": "echo \"String slashBody() => 'alt';\" > $@",
        "//conditions:default": "echo \"String slashBody() => 'main';\" > $@",
    }),
)

flutter_library(
    name = "sub/slash_body",
    package_name = "test_group_modes",
    srcs = ["lib/slash_body.dart"],
)

flavor_library(
    name = "sub/slash_body_alt",
    flavor = "alt",
    library = ":sub/slash_body",
)

flutter_application(
    name = "app/slash_body",
    package_name = "test_group_modes",
    defines = ["A=1"],
    main = "lib/app_slash_body.dart",
    tags = ["manual"],
    deps = [
        ":sub/slash_body",
        ":sub/slash_body_alt",
        "@deps//:flutter",
    ],
)
BZL

cat > "$TG/modes/lib/flavor_app_comment.dart" <<'DART'
import 'package:flutter/widgets.dart';
import 'package:test_group_modes/flavor_comment.dart';
void main() => runApp(Text(flavorComment(), textDirection: TextDirection.ltr));
DART

cat > "$TG/modes/lib/flavor_app_env.dart" <<'DART'
import 'package:flutter/widgets.dart';
import 'package:test_group_modes/flavor_env.dart';
void main() => runApp(Text(flavorEnv(), textDirection: TextDirection.ltr));
DART

cat > "$TG/modes/lib/flavor_app_tri_diff.dart" <<'DART'
import 'package:flutter/widgets.dart';
import 'package:test_group_modes/flavor_tri_diff.dart';
void main() => runApp(Text(flavorTriDiff(), textDirection: TextDirection.ltr));
DART

cat > "$TG/modes/lib/app_slash_body.dart" <<'DART'
import 'package:flutter/widgets.dart';
import 'package:test_group_modes/slash_body.dart';
void main() => runApp(Text(slashBody(), textDirection: TextDirection.ltr));
DART

section "1. Existing new e2e cases + edit check"
(
  cd "$TG"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:app_of_two_modes //modes:flavor_app_same
  echo "app_of_two_modes+flavor_app_same rc=$?"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_body > "$WORK/body.log" 2>&1
  echo "flavor_app_body rc=$?"
  tail -n 30 "$WORK/body.log"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_two > "$WORK/two.log" 2>&1
  echo "flavor_app_two rc=$?"
  tail -n 30 "$WORK/two.log"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" --experimental_output_paths=strip //modes:flavor_app_same > "$WORK/strip.log" 2>&1
  echo "strip rc=$?"
  tail -n 15 "$WORK/strip.log"
  "$BAZEL_BIN" "${SFLAGS[@]}" aquery "${BFLAGS[@]}" --experimental_output_paths=strip 'mnemonic("FlutterTwinBuildCheck", //modes:flavor_app_same)' 2>&1 | head -n 40
  # Edit flavor_same.dart and confirm 'edited' actually lands in flavor_app_same.dill
  sed -i "s/=> 'same';/=> 'edited';/" modes/lib/flavor_same.dart
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_same > "$WORK/edit.log" 2>&1
  echo "edit rc=$?"
  python3 - <<'PY'
import glob
for p in glob.glob('bazel-bin/modes/flavor_app_same.dill'):
    b = open(p, 'rb').read()
    print(p, 'has_edited=', b'edited' in b, 'has_same=', b"'same'" in b)
PY
  sed -i "s/=> 'edited';/=> 'same';/" modes/lib/flavor_same.dart
)

section "2. Probe A (.texts mismatch with equal .koutline and .kmod)"
(
  cd "$TG"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_comment > "$WORK/comment.log" 2>&1
  echo "flavor_app_comment (embed_sources=true default) rc=$?"
  tail -n 20 "$WORK/comment.log"
  echo "flavor_app_comment stamp:"
  cat bazel-bin/modes/flavor_app_comment.flavour_dup/*.ok 2>&1 || true
  python3 - <<'PY'
import glob, hashlib, os
def tree_hash(d):
    if not os.path.isdir(d):
        return hashlib.sha256(open(d,'rb').read()).hexdigest() if os.path.isfile(d) else 'MISSING'
    h = hashlib.sha256()
    for root, dirs, files in os.walk(d, followlinks=True):
        dirs.sort()
        for f in sorted(files):
            fp = os.path.join(root, f)
            rel = os.path.relpath(fp, d)
            h.update(rel.encode() + b'\0' + open(fp, 'rb').read() + b'\0')
    return h.hexdigest()[:16]
for pat in ['bazel-out/*/bin/modes/flavor_comment.flutter.koutline',
            'bazel-out/*/bin/modes/flavor_comment.flutter.kmod',
            'bazel-out/*/bin/modes/flavor_comment.flutter.texts',
            'bazel-out/*/bin/modes/flavor_comment.flutter.env']:
    for p in sorted(glob.glob(pat)):
        print(tree_hash(p), p)
b = open('bazel-bin/modes/flavor_app_comment.dill', 'rb').read()
print('dill has // main:', b'// main' in b, 'has // alt :', b'// alt ' in b)
PY
)

section "3. Probe B (.env mismatch with equal .koutline and .kmod)"
(
  cd "$TG"
  for flag in "" "--@rules_flutter//flutter:embed_sources=false"; do
    echo "--- flag=[$flag] ---"
    "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" $flag //modes:flavor_app_env > "$WORK/env.log" 2>&1
    echo "flavor_app_env rc=$?"
    tail -n 15 "$WORK/env.log"
    "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" $flag //modes:flavor_app_env_rev > "$WORK/env_rev.log" 2>&1
    echo "flavor_app_env_rev rc=$?"
    tail -n 15 "$WORK/env_rev.log"
    python3 - <<'PY'
import glob, hashlib, os
def tree_hash(d):
    if not os.path.isdir(d):
        return hashlib.sha256(open(d,'rb').read()).hexdigest()[:16] if os.path.isfile(d) else 'MISSING'
    h = hashlib.sha256()
    for root, dirs, files in os.walk(d, followlinks=True):
        dirs.sort()
        for f in sorted(files):
            fp = os.path.join(root, f)
            rel = os.path.relpath(fp, d)
            h.update(rel.encode() + b'\0' + open(fp, 'rb').read() + b'\0')
    return h.hexdigest()[:16]
for pat in ['bazel-out/*/bin/modes/flavor_env.flutter.koutline',
            'bazel-out/*/bin/modes/flavor_env.flutter.kmod',
            'bazel-out/*/bin/modes/flavor_env.flutter.texts',
            'bazel-out/*/bin/modes/flavor_env.flutter.env',
            'bazel-out/*/bin/modes/flavor_env.flutter.excluded']:
    for p in sorted(glob.glob(pat)):
        extra = ''
        if p.endswith('.env'):
            extra = ' ' + open(p).read().strip()
        print(tree_hash(p), p + extra)
for dill in ['bazel-bin/modes/flavor_app_env.dill', 'bazel-bin/modes/flavor_app_env_rev.dill']:
    if os.path.exists(dill):
        b = open(dill, 'rb').read()
        print(dill, 'has_from_app=', b'from_app' in b, 'has_same=', b'same' in b)
PY
  done
)

section "4. Probe C (3 builds: A==B==C and A==B!=C)"
(
  cd "$TG"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_tri_same > "$WORK/tri_same.log" 2>&1
  echo "tri_same rc=$?"
  "$BAZEL_BIN" "${SFLAGS[@]}" aquery "${BFLAGS[@]}" 'mnemonic("FlutterTwinBuildCheck", //modes:flavor_app_tri_same)' 2>&1 | grep -E "Mnemonic:|Outputs:" | head -n 20
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_tri_diff > "$WORK/tri_diff.log" 2>&1
  echo "tri_diff rc=$?"
  tail -n 20 "$WORK/tri_diff.log"
)

section "5. Probe D (slashes in target names + cquery validation)"
(
  cd "$TG"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:app/slash_body > "$WORK/slash.log" 2>&1
  echo "app/slash_body rc=$?"
  tail -n 20 "$WORK/slash.log"
  # Run the exact cquery printed by flavor_app_body
  "$BAZEL_BIN" "${SFLAGS[@]}" cquery "${BFLAGS[@]}" --noimplicit_deps "allpaths(//modes:flavor_app_body, filter('//:?modes.flavor_body$', deps(//modes:flavor_app_body)))" > "$WORK/cquery_body.log" 2>&1
  echo "cquery_body rc=$?"
  cat "$WORK/cquery_body.log"
)

section "6. Probe E (aquery one-build app: base 24c885f96 vs HEAD)"
BASE_WT="$WORK/base_wt"
if git -C "$REPO_ROOT" cat-file -e 24c885f96e050d73cda35d5849f6d076a3d68654 2>/dev/null || git -C "$REPO_ROOT" fetch --depth=20 origin 24c885f96e050d73cda35d5849f6d076a3d68654 >/dev/null 2>&1; then
  if git -C "$REPO_ROOT" worktree add --detach "$BASE_WT" 24c885f96e050d73cda35d5849f6d076a3d68654 >/dev/null 2>&1; then
    TG_OLD="$WORK/tg_old"
    make_tg_copy "$TG_OLD" "$BASE_WT/rules_flutter" "$BASE_WT/rules_dart"
    for target in //modes:app //modes:app_with_define; do
      (cd "$TG_OLD" && "$BAZEL_BIN" "${SFLAGS[@]}" aquery "${BFLAGS[@]}" "deps($target)" --output=textproto > "$WORK/aq_old.txt" 2>"$WORK/aq_old.err")
      echo "aq_old $target rc=$?"
      (cd "$TG" && "$BAZEL_BIN" "${SFLAGS[@]}" aquery "${BFLAGS[@]}" "deps($target)" --output=textproto > "$WORK/aq_new.txt" 2>"$WORK/aq_new.err")
      echo "aq_new $target rc=$?"
      python3 - "$target" "$WORK/aq_old.txt" "$WORK/aq_new.txt" <<'PY'
import sys, re
target, f1, f2 = sys.argv[1:]
def keys(path):
    t = open(path).read()
    ms = re.findall(r'action_key:\s*"([^"]+)"', t)
    mn = re.findall(r'mnemonic:\s*"([^"]+)"', t)
    return len(ms), set(ms), mn.count('FlutterTwinBuildCheck')
n1, s1, c1 = keys(f1)
n2, s2, c2 = keys(f2)
print(target, 'old_actions=', n1, 'new_actions=', n2, 'twin_old=', c1, 'twin_new=', c2,
      'only_old=', len(s1 - s2), 'only_new=', len(s2 - s1))
PY
    done
    (cd "$TG_OLD" && "$BAZEL_BIN" shutdown >/dev/null 2>&1 || true)
    git -C "$REPO_ROOT" worktree remove --force "$BASE_WT" >/dev/null 2>&1 || true
    BASE_WT=""
  else
    echo "SKIP: could not create base worktree"
    BASE_WT=""
  fi
else
  echo "SKIP: base commit 24c885f96 not available in clone"
  BASE_WT=""
fi

section "7. Probe F (released rules_dart 1.14.0 with this rules_flutter)"
RD_TAR="$WORK/rules_dart-v1.14.0.tar.gz"
RD_DIR="$WORK/rules_dart_1_14_0"
if curl -fsSL -o "$RD_TAR" "https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v1.14.0/rules_dart-v1.14.0.tar.gz"; then
  mkdir -p "$RD_DIR"
  tar -xzf "$RD_TAR" -C "$RD_DIR" --strip-components=1
  TG_SKEW="$WORK/tg_skew"
  make_tg_copy "$TG_SKEW" "$REPO_ROOT/rules_flutter" "$RD_DIR"
  (
    cd "$TG_SKEW"
    "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_same > "$WORK/skew_same.log" 2>&1
    echo "skew rules_dart 1.14.0 flavor_app_same rc=$?"
    tail -n 15 "$WORK/skew_same.log"
    "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_body > "$WORK/skew_body.log" 2>&1
    echo "skew rules_dart 1.14.0 flavor_app_body rc=$?"
    tail -n 20 "$WORK/skew_body.log"
    "$BAZEL_BIN" shutdown >/dev/null 2>&1 || true
  )
else
  echo "FAILED to download rules_dart-v1.14.0.tar.gz"
fi

section "8. Probe G (twin_build_check.dart direct edge cases)"
OUT_BASE="$(cd "$TG" && "$BAZEL_BIN" "${SFLAGS[@]}" info output_base 2>/dev/null || true)"
DART_BIN="$(find "$OUT_BASE/external" -path '*/bin/dart' -type f 2>/dev/null | head -n 1 || true)"
echo "DART_BIN=${DART_BIN:-MISSING}"
if [ -n "$DART_BIN" ]; then
  EDGE="$WORK/edge"
  mkdir -p "$EDGE/a.koutline" "$EDGE/b.koutline" "$EDGE/a.kmod" "$EDGE/b.kmod" "$EDGE/bad_sym"
  printf 'x' > "$EDGE/a.koutline/f.dill"
  printf 'x' > "$EDGE/b.koutline/f.dill"
  printf 'y' > "$EDGE/a.kmod/0.dill"
  printf 'y' > "$EDGE/b.kmod/0.dill"
  ln -s "$EDGE/does_not_exist" "$EDGE/bad_sym/dangling.dill"
  HOME=/nonexistent "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" \
    --first-outline "$EDGE/a.koutline" --second-outline "$EDGE/b.koutline" \
    --first-kmod "$EDGE/a.kmod" --second-kmod "$EDGE/b.kmod" \
    --stamp "$EDGE/ok.stamp" --message "msg" > "$WORK/edge_home.log" 2>&1
  echo "HOME=/nonexistent rc=$?"
  cat "$WORK/edge_home.log"
  "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" \
    --first-outline "$EDGE/a.koutline" --second-outline "$EDGE/bad_sym" \
    --first-kmod "$EDGE/a.kmod" --second-kmod "$EDGE/b.kmod" \
    --stamp "$EDGE/bad.stamp" --message "expected msg" > "$WORK/edge_sym.log" 2>&1
  echo "broken_symlink rc=$?"
  cat "$WORK/edge_sym.log"
  "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" --only-one > "$WORK/edge_odd.log" 2>&1
  echo "odd_args rc=$? out=[$(cat "$WORK/edge_odd.log")]"
fi

section "9. Red checks for new tests (in temp worktree)"
MUT_WT="$WORK/mut_wt"
git -C "$REPO_ROOT" worktree add --detach "$MUT_WT" HEAD >/dev/null
run_mut_dart() {
  local label="$1"
  local pycode="$2"
  local orig="$MUT_WT/rules_flutter/flutter/private/tools/twin_build_check.dart"
  cp "$orig" "$WORK/tbc.orig"
  python3 - "$orig" "$pycode" <<'PY'
import sys
p, code = sys.argv[1:]
s = open(p).read()
ns = {'s': s}
exec(code, ns)
assert ns['s'] != s, 'mutation did not change file'
open(p, 'w').write(ns['s'])
PY
  (cd "$MUT_WT/rules_flutter" && "$BAZEL_BIN" "${SFLAGS[@]}" test "${BFLAGS[@]}" --test_output=errors //flutter/private/tools:twin_build_check_test > "$WORK/mut.log" 2>&1)
  local rc=$?
  cp "$WORK/tbc.orig" "$orig"
  echo "MUT dart [$label] rc=$rc (expect non-zero)"
  grep -E "FAIL|\[E\]|failed" "$WORK/mut.log" | head -n 5 || true
}
run_mut_dart "drop_byte_compare" "s = s.replace('if (bx[i] != by[i]) return \'different bytes: \$name\';', 'if (false) return \'different bytes: \$name\';')"
run_mut_dart "skip_kmod_compare" "s = s.replace('compareDirectories(opts[need[2]]!, opts[need[3]]!)', 'null')"
run_mut_dart "drop_missing_check" "s = s.replace(\"if (x == null || y == null) return 'missing \$name';\", 'if (x == null || y == null) continue;')"
run_mut_dart "follow_links_false" "s = s.replace('root.listSync(recursive: true)', 'root.listSync(recursive: true, followLinks: false)')"
run_mut_dart "skip_stamp_write" "s = s.replace(\"File(_long(opts['--stamp']!)).writeAsStringSync('ok\\\\n');\", '')"

run_mut_bzl() {
  local label="$1"
  local rel="$2"
  local pycode="$3"
  local orig="$MUT_WT/$rel"
  cp "$orig" "$WORK/bzl.orig"
  python3 - "$orig" "$pycode" <<'PY'
import sys
p, code = sys.argv[1:]
s = open(p).read()
ns = {'s': s}
exec(code, ns)
assert ns['s'] != s, 'mutation did not change file'
open(p, 'w').write(ns['s'])
PY
  (cd "$MUT_WT/rules_flutter" && "$BAZEL_BIN" "${SFLAGS[@]}" test "${BFLAGS[@]}" --test_output=errors //flutter/tests:debug_modular_app_test > "$WORK/mut.log" 2>&1)
  local rc=$?
  cp "$WORK/bzl.orig" "$orig"
  echo "MUT bzl [$label] rc=$rc (expect non-zero)"
  grep -E "FAIL|Error:|failed" "$WORK/mut.log" | head -n 5 || true
}
run_mut_bzl "restore_refuse_two_builds" "rules_flutter/flutter/private/flutter_kernel_module.bzl" "s = s.replace('if not can_check:', 'if True:')"
run_mut_bzl "drop_dup_check_append" "rules_flutter/flutter/private/flutter_kernel_module.bzl" "s = s.replace('dup_checks.append(_twin_build_check_action(ctx, len(dup_checks), _two_builds_message(ctx, infos, nodes, first, node), first, node))', 'pass')"
run_mut_bzl "drop_cquery_line" "rules_flutter/flutter/private/flutter_kernel_module.bzl" "s = s.replace('if pattern:', 'if False:')"
run_mut_bzl "drop_validation_wiring" "rules_flutter/flutter/private/flutter_application.bzl" "s = s.replace(' + getattr(compilation, \"twin_checks\", [])', '')"
run_mut_dart "drop_missing_dir_check" "s = s.replace('if (fa == null || fb == null) return', 'if (false) return')"

section "DONE"
