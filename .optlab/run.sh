#!/usr/bin/env bash
# Clean-up: one plist scanner for merge_plists and the xtool Info.plist reader.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
tools merge_plists xtool_pack
python3 -I - "$W" "$HEAD" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import os, random, subprocess, sys
w, head = sys.argv[1:]; random.seed(6)
files = [os.path.join(head, f) for f in subprocess.run(["git", "-C", head, "ls-files"], capture_output=True, text=True).stdout.split("\n") if f.endswith((".plist", ".entitlements"))]
add = w + "/add.plist"
open(add, "w").write('<plist version="1.0"><dict><key>NSBonjourServices</key><array><string>_dartVmService._tcp</string></array><key>CFBundleName</key><string>x</string></dict></plist>')
texts = []
for f in files:
    b = open(f, "rb").read()
    if b.startswith(b"bplist"): continue
    texts.append(b)
orig = len(texts); pieces = [b"<", b">", b"/>", b"<!--", b"-->", b"<?", b"?>", b"</dict>", b"<key>a</key>", b"<string/>", b"<true />", b'"', b"", b" ", b"<!DOCTYPE"]
for _ in range(1500):
    b = random.choice(texts[:orig]); i = random.randrange(len(b) + 1); j = min(len(b), i + random.choice([0, 1, 3, 10, 40])); texts.append(b[:i] + random.choice(pieces) + b[j:])
n = same = ok = 0
for b in texts:
    open(w + "/in.plist", "wb").write(b)
    for mode in (["supplement"] if len(b) % 3 else ["strict-add", "add-absent"]):
        r = []
        for s in "ab":
            o = f"{w}/{s}.out"
            if os.path.exists(o): os.remove(o)
            p = subprocess.run([f"{w}/{s}/merge_plists", "--mode", mode, "--base", w + "/in.plist", "--addition", add, "--drop-empty", "CFBundleIconFile", "--output", o], capture_output=True)
            r.append((p.returncode, p.stdout, p.stderr, open(o, "rb").read() if os.path.exists(o) else None))
        n += 1; same += r[0] == r[1]; ok += r[0][0] == 0
        if r[0] != r[1]: print("DIFFERENT", r); raise SystemExit(1)
print(f"merge_plists: {n} merges ({orig} property lists of the repository and 1500 damaged copies), exit code, message and output equal in {same}; {ok} of them succeed")
P
I=$HEAD/rules_flutter/e2e/ios_example/ios/Runner/Info.plist; say "Info.plist: $(stat -c %s "$I") bytes"
for s in a b; do say "$s: merge_plists $(stat -c %s "$W/$s/merge_plists") bytes, xtool_pack $(stat -c %s "$W/$s/xtool_pack") bytes"; done
R='for i in $(seq 50); do'
python3 "$AB" --name merge-plists-x50 --pairs 12 --a "$R $W/a/merge_plists --mode supplement --base $I --addition $W/add.plist --output $W/o; done" --b "$R $W/b/merge_plists --mode supplement --base $I --addition $W/add.plist --output $W/o; done"
ttest //flutter/private/tools:merge_plists_test //flutter/private/tools:xtool_pack_test //flutter/private/tools:native_exe_output_test $(cd "$HEAD/rules_flutter"; bazel query 'filter("plist", tests(//flutter/tests:all))' 2>/dev/null) 2>&1 | tee "$OUT/test.log" | tail -20
bazel_check() { (cd "$HEAD/rules_flutter" && bazel build "${BZ[@]}" --output_groups=+dart_analyze //flutter/private/tools:merge_plists //flutter/private/tools:xtool_pack); }; bazel_check
say "$(grep -E '^Executed|FAILED' "$OUT/test.log" | tr '\n' ';')"
git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" -- rules_flutter | cat
