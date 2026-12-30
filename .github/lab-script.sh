#!/usr/bin/env bash
set +e
set -uo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"
WORK="$(mktemp -d)"
BASE_WT=""
TG=""
TG_OLD=""
MUT_WT=""
BAZEL_BIN="${BAZEL:-bazel}"
SFLAGS=(--max_idle_secs=300 --host_jvm_args=-Xmx1000m)
BFLAGS=(--jobs=3 --local_resources=memory=3500)

cleanup() {
  for d in "$TG" "$TG_OLD" "$MUT_WT/rules_flutter"; do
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

make_tg_copy() {
  local dest="$1" rf="$2" rd="$3"
  mkdir -p "$dest"
  cp -a "$REPO_ROOT/rules_flutter/e2e/test_group/." "$dest/"
  rm -f "$dest/MODULE.bazel.lock"
  python3 - "$dest/MODULE.bazel" "$rf" "$rd" <<'PY'
import sys, re
p, rf, rd = sys.argv[1:]
txt = open(p).read()
txt = re.sub(r'(local_path_override\(\s*module_name = "ai_rules_flutter",\s*path = ")[^"]*(")', r'\1' + rf + r'\2', txt)
txt = re.sub(r'(local_path_override\(\s*module_name = "ai_rules_dart",\s*path = ")[^"]*(")', r'\1' + rd + r'\2', txt)
open(p, 'w').write(txt)
PY
}

TG="$WORK/tg"
make_tg_copy "$TG" "$REPO_ROOT/rules_flutter" "$REPO_ROOT/rules_dart"

cat > "$TG/modes/extra_define.bzl" <<'BZL'
load("@rules_dart//dart:providers.bzl", "DartInfo")

def _xd_impl(_settings, attr):
    return {"@rules_flutter//flutter:extra_dart_defines": attr.defines}

_xd = transition(
    implementation = _xd_impl,
    inputs = [],
    outputs = ["@rules_flutter//flutter:extra_dart_defines"],
)

def _xd_lib_impl(ctx):
    return [ctx.attr.library[DartInfo], ctx.attr.library[DefaultInfo]]

xd_library = rule(
    implementation = _xd_lib_impl,
    attrs = {
        "defines": attr.string_list(mandatory = True),
        "library": attr.label(mandatory = True, providers = [DartInfo]),
    },
    cfg = _xd,
)
BZL

cat >> "$TG/modes/BUILD.bazel" <<'BZL'
load(":extra_define.bzl", "xd_library")

genrule(
    name = "flavor_cmt_dart",
    outs = ["lib/flavor_cmt.dart"],
    cmd = select({
        ":flavor_alt_setting": "printf \"String flavorCmt() => 'same'; // REV1972_ALT_CMT\\n\" > $@",
        "//conditions:default": "printf \"String flavorCmt() => 'same'; // REV1972_MAIN_CMT\\n\" > $@",
    }),
)

# Wait: make both comments exact same length!
genrule(
    name = "flavor_cmt_eq_dart",
    outs = ["lib/flavor_cmt_eq.dart"],
    cmd = select({
        ":flavor_alt_setting": "printf \"String flavorCmtEq() => 'same'; // REV1972_ALTX_CMT\\n\" > $@",
        "//conditions:default": "printf \"String flavorCmtEq() => 'same'; // REV1972_MAIN_CMT\\n\" > $@",
    }),
)

flutter_library(
    name = "flavor_cmt_eq",
    package_name = "test_group_modes",
    srcs = ["lib/flavor_cmt_eq.dart"],
)

flavor_library(
    name = "flavor_cmt_eq_alt",
    flavor = "alt",
    library = ":flavor_cmt_eq",
)

flutter_application(
    name = "flavor_app_cmt_eq",
    package_name = "test_group_modes",
    defines = ["A=1"],
    main = "lib/flavor_app_cmt_eq.dart",
    tags = ["manual"],
    deps = [
        ":flavor_cmt_eq",
        ":flavor_cmt_eq_alt",
        "@deps//:flutter",
    ],
)

flutter_application(
    name = "flavor_app_cmt_eq_rev",
    package_name = "test_group_modes",
    defines = ["A=1"],
    main = "lib/flavor_app_cmt_eq.dart",
    tags = ["manual"],
    deps = [
        ":flavor_cmt_eq_alt",
        ":flavor_cmt_eq",
        "@deps//:flutter",
    ],
)

flutter_library(
    name = "xd_env",
    package_name = "test_group_modes",
    srcs = ["lib/xd_env.dart"],
)

xd_library(
    name = "xd_env_same",
    defines = ["REV1972_X=same"],
    library = ":xd_env",
)

flutter_application(
    name = "xd_app",
    package_name = "test_group_modes",
    defines = ["REV1972_X=from_app"],
    main = "lib/xd_app.dart",
    tags = ["manual"],
    deps = [
        ":xd_env",
        ":xd_env_same",
        "@deps//:flutter",
    ],
)

flutter_application(
    name = "xd_app_rev",
    package_name = "test_group_modes",
    defines = ["REV1972_X=from_app"],
    main = "lib/xd_app.dart",
    tags = ["manual"],
    deps = [
        ":xd_env_same",
        ":xd_env",
        "@deps//:flutter",
    ],
)

flutter_library(
    name = "no_env_lib",
    package_name = "test_group_modes",
    srcs = ["lib/flavor_same.dart"],
)
BZL

cat > "$TG/modes/lib/flavor_app_cmt_eq.dart" <<'DART'
import 'package:flutter/widgets.dart';
import 'package:test_group_modes/flavor_cmt_eq.dart';
void main() => runApp(Text(flavorCmtEq(), textDirection: TextDirection.ltr));
DART

cat > "$TG/modes/lib/xd_env.dart" <<'DART'
String xdEnv() => const String.fromEnvironment('REV1972_X', defaultValue: 'same');
DART

cat > "$TG/modes/lib/xd_app.dart" <<'DART'
import 'package:flutter/widgets.dart';
import 'package:test_group_modes/xd_env.dart';
void main() => runApp(Text(xdEnv(), textDirection: TextDirection.ltr));
DART

echo "=== 1. Probe A (.texts mismatch with unique equal-length tokens) ==="
(
  cd "$TG"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:flavor_app_cmt_eq //modes:flavor_app_cmt_eq_rev > "$WORK/cmt.log" 2>&1
  echo "cmt_eq build rc=$?"
  tail -n 20 "$WORK/cmt.log"
  python3 - <<'PY'
import glob, hashlib, os
def h(p):
    if os.path.isfile(p):
        return hashlib.sha256(open(p,'rb').read()).hexdigest()[:16]
    if os.path.isdir(p):
        s = hashlib.sha256()
        for r, ds, fs in os.walk(p, followlinks=True):
            ds.sort()
            for f in sorted(fs):
                fp = os.path.join(r, f)
                s.update(os.path.relpath(fp, p).encode() + b'\0' + open(fp,'rb').read() + b'\0')
        return s.hexdigest()[:16]
    return 'MISSING'
for suf in ['koutline', 'kmod', 'texts', 'env']:
    for p in sorted(glob.glob(f'bazel-out/*/bin/modes/flavor_cmt_eq.app_debug.tracked.flutter.{suf}')):
        print(suf, h(p), p)
for app in ['flavor_app_cmt_eq', 'flavor_app_cmt_eq_rev']:
    d = f'bazel-bin/modes/{app}.dill'
    if os.path.exists(d):
        b = open(d, 'rb').read()
        print(app, 'has_MAIN=', b'REV1972_MAIN_CMT' in b, 'has_ALTX=', b'REV1972_ALTX_CMT' in b)
PY
)

echo "=== 2. Probe B (.env mismatch via extra_dart_defines transition, same source) ==="
(
  cd "$TG"
  "$BAZEL_BIN" "${SFLAGS[@]}" build "${BFLAGS[@]}" //modes:xd_app //modes:xd_app_rev > "$WORK/xd.log" 2>&1
  echo "xd_app build rc=$?"
  tail -n 25 "$WORK/xd.log"
  python3 - <<'PY'
import glob, hashlib, os
def h(p):
    if os.path.isfile(p):
        return hashlib.sha256(open(p,'rb').read()).hexdigest()[:16]
    if os.path.isdir(p):
        s = hashlib.sha256()
        for r, ds, fs in os.walk(p, followlinks=True):
            ds.sort()
            for f in sorted(fs):
                fp = os.path.join(r, f)
                s.update(os.path.relpath(fp, p).encode() + b'\0' + open(fp,'rb').read() + b'\0')
        return s.hexdigest()[:16]
    return 'MISSING'
for suf in ['koutline', 'kmod', 'texts', 'env', 'excluded']:
    for p in sorted(glob.glob(f'bazel-out/*/bin/modes/xd_env.app_debug.tracked.flutter.{suf}')):
        extra = (' ' + open(p).read().strip()) if suf == 'env' else ''
        print(suf, h(p), p + extra)
for app in ['xd_app', 'xd_app_rev']:
    d = f'bazel-bin/modes/{app}.dill'
    if os.path.exists(d):
        b = open(d, 'rb').read()
        print(app, 'has_from_app=', b'from_app' in b, 'has_REV1972_X_eq_same=', b"'same'" in b)
PY
  "$BAZEL_BIN" "${SFLAGS[@]}" aquery "${BFLAGS[@]}" 'mnemonic("DartKernel", //modes:xd_app) + mnemonic("DartKernel", //modes:xd_app_rev)' 2>&1 | grep -E "Outputs:.*xd_env|extra_dart|REV1972_X" | head -n 40
)

echo "=== 3. Probe E detail (which 24 actions differed in //modes:app?) ==="
BASE_WT="$WORK/base_wt"
if git -C "$REPO_ROOT" cat-file -e 24c885f96e050d73cda35d5849f6d076a3d68654 2>/dev/null; then
  git -C "$REPO_ROOT" worktree add --detach "$BASE_WT" 24c885f96e050d73cda35d5849f6d076a3d68654 >/dev/null 2>&1
  TG_OLD="$WORK/tg_old"
  make_tg_copy "$TG_OLD" "$BASE_WT/rules_flutter" "$BASE_WT/rules_dart"
  (cd "$TG_OLD" && "$BAZEL_BIN" "${SFLAGS[@]}" aquery "${BFLAGS[@]}" 'deps(//modes:app)' --output=textproto > "$WORK/aq_old.txt" 2>/dev/null)
  (cd "$TG" && "$BAZEL_BIN" "${SFLAGS[@]}" aquery "${BFLAGS[@]}" 'deps(//modes:app)' --output=textproto > "$WORK/aq_new.txt" 2>/dev/null)
  python3 - "$WORK/aq_old.txt" "$WORK/aq_new.txt" <<'PY'
import sys, re
def parse(path):
    t = open(path).read()
    # split on actions { blocks
    blocks = t.split('\nactions {')
    out = {}
    for b in blocks[1:]:
        ak = re.search(r'action_key:\s*"([^"]+)"', b)
        mn = re.search(r'mnemonic:\s*"([^"]+)"', b)
        args = re.findall(r'arguments:\s*"([^"]*)"', b)
        if ak:
            out[ak.group(1)] = (mn.group(1) if mn else '?', args[:6])
    return out
o, n = parse(sys.argv[1]), parse(sys.argv[2])
print('total old=', len(o), 'new=', len(n), 'only_old=', len(set(o)-set(n)), 'only_new=', len(set(n)-set(o)))
for k in sorted(set(o)-set(n))[:10]:
    print('OLD:', o[k])
for k in sorted(set(n)-set(o))[:10]:
    print('NEW:', n[k])
PY
  (cd "$TG_OLD" && "$BAZEL_BIN" shutdown >/dev/null 2>&1 || true)
  git -C "$REPO_ROOT" worktree remove --force "$BASE_WT" >/dev/null 2>&1 || true
  BASE_WT=""
fi

echo "=== 4. Probe G (twin_build_check.dart direct edge cases on Linux) ==="
OUT_BASE="$(cd "$TG" && "$BAZEL_BIN" "${SFLAGS[@]}" info output_base 2>/dev/null | tail -n 1)"
DART_BIN="$(ls -1 "$OUT_BASE"/external/*flutter_linux*/dart-sdk/bin/dart 2>/dev/null | head -n 1 || true)"
echo "OUT_BASE=$OUT_BASE DART_BIN=$DART_BIN"
if [ -n "$DART_BIN" ]; then
  EDGE="$WORK/edge"
  mkdir -p "$EDGE/a.koutline" "$EDGE/b.koutline" "$EDGE/a.kmod" "$EDGE/b.kmod" "$EDGE/bad_sym" "$EDGE/space dir/x.koutline"
  printf 'x' > "$EDGE/a.koutline/f.dill"
  printf 'x' > "$EDGE/b.koutline/f.dill"
  printf 'y' > "$EDGE/a.kmod/0.dill"
  printf 'y' > "$EDGE/b.kmod/0.dill"
  printf 'x' > "$EDGE/space dir/x.koutline/f.dill"
  ln -s "$EDGE/does_not_exist" "$EDGE/bad_sym/dangling.dill"
  HOME=/nonexistent "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" \
    --first-outline "$EDGE/a.koutline" --second-outline "$EDGE/space dir/x.koutline" \
    --first-kmod "$EDGE/a.kmod" --second-kmod "$EDGE/b.kmod" \
    --stamp "$EDGE/ok.stamp" --message "msg" 2>&1
  echo "HOME=/nonexistent+space rc=$?"
  "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" \
    --first-outline "$EDGE/a.koutline" --second-outline "$EDGE/bad_sym" \
    --first-kmod "$EDGE/a.kmod" --second-kmod "$EDGE/b.kmod" \
    --stamp "$EDGE/bad.stamp" --message "expected msg" 2>&1
  echo "broken_symlink rc=$?"
  "$DART_BIN" "$REPO_ROOT/rules_flutter/flutter/private/tools/twin_build_check.dart" --only-one 2>&1
  echo "odd_args rc=$?"
fi

echo "=== 5. Cleanly formatted red checks for twin_build_check_test ==="
MUT_WT="$WORK/mut_wt"
git -C "$REPO_ROOT" worktree add --detach "$MUT_WT" HEAD >/dev/null 2>&1
FMT_ORIG="$MUT_WT/rules_flutter/flutter/private/tools/twin_build_check.dart"
cp "$FMT_ORIG" "$WORK/tbc.orig"
run_mut() {
  local label="$1" old="$2" new="$3"
  cp "$WORK/tbc.orig" "$FMT_ORIG"
  python3 - "$FMT_ORIG" "$old" "$new" <<'PY'
import sys
p, o, n = sys.argv[1:]
s = open(p).read()
assert o in s, f'missing snippet: {o!r}'
open(p, 'w').write(s.replace(o, n, 1))
PY
  (cd "$MUT_WT/rules_flutter" && "$BAZEL_BIN" "${SFLAGS[@]}" test "${BFLAGS[@]}" --test_output=errors //flutter/private/tools:twin_build_check_test > "$WORK/mut.log" 2>&1)
  local rc=$?
  echo "MUT [$label] rc=$rc"
  grep -E "FAIL|\[E\]|FAILED" "$WORK/mut.log" | head -n 6
}
run_mut "skip_kmod_compare" "compareDirectories(opts[need[2]]!, opts[need[3]]!)" "compareDirectories(opts[need[0]]!, opts[need[1]]!)"
run_mut "follow_links_false" "root.listSync(recursive: true)" "root.listSync(
    recursive: true,
    followLinks: false,
  )"
run_mut "skip_stamp_write" "  File(_long(opts['--stamp']!)).writeAsStringSync('ok\n');
" ""
run_mut "drop_missing_dir_check" "if (fa == null || fb == null) return 'cannot read \${fa == null ? a : b}';" "if (fa == null || fb == null) return null;"

echo "DONE"
