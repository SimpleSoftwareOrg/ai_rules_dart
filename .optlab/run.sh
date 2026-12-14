#!/usr/bin/env bash
# One Dart edit of e2e/hello_world's macOS debug app. A = as today (zip, unzip, sign, zip), B = rules_apple's tree-artifact outputs. Same rules.
set -euo pipefail
W="$RUNNER_TEMP/w"; mkdir -p "$W"; OUT="$GITHUB_WORKSPACE/optlab-out"; T=//:hello_world_macos
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
git -C "$HEAD" show origin/optlab/L6/macos-release:.optlab/run.sh > "$W/old.sh"
python3 - "$W" <<'P'
import re, sys
w = sys.argv[1]; s = open(w + "/old.sh").read()
for n in ("edit.py", "prof.py"): open(w + "/" + n, "w").write(re.search(r"cat > \"\$W/" + re.escape(n) + r"\" <<'P'\n(.*?)\nP\n", s, re.S).group(1).replace('x["dur"]', 'x.get("dur", 0)') + "\n")
P
cat > "$W/b.sh" <<S
set -euo pipefail
s=\$1; shift; F=(); [[ \$s == b ]] && F=(--@rules_apple//apple/build_settings:use_tree_artifacts_outputs=true)
cd "$BASE/rules_flutter/e2e/hello_world"
bazel --output_base="$RUNNER_TEMP/ob-\$s" build -c dbg --disk_cache="$RUNNER_TEMP/dc" --repository_cache="$RUNNER_TEMP/rc" --symlink_prefix="$W/\$s-" \${F[@]+"\${F[@]}"} "\$@" $T
S
try() { "$@" > "$OUT/last.log" 2>&1 || { tail -100 "$OUT/last.log"; exit 1; }; }
for s in a b; do t0=$(date +%s); try bash "$W/b.sh" $s; say "first build $s: $(( $(date +%s) - t0 )) s"; done
# the two apps: contents, links, signatures, start
mkdir -p "$W/xa"; ditto -x -k "$W/a-bin/hello_world_macos.zip" "$W/xa"; AA=$(find "$W/xa" -maxdepth 1 -name "*.app"); BB=$(find "$W/b-bin/hello_world_macos_archive-root/" -maxdepth 2 -name "*.app" | sed -n 1p); [[ -d "$AA" && -d "$BB" ]] || { find "$W/b-bin/hello_world_macos_archive-root/" "$W/xa" -maxdepth 3; exit 1; }; echo "A $AA; B $BB"; mkdir -p "$W/xb"; cp -R "$BB" "$W/xb/"; BC="$W/xb/$(basename "$BB")"; chmod -R u+w "$BC"
lst() { (cd "$1" && find . -type l -exec sh -c 'echo "link $1 -> $(readlink "$1")"' _ {} \; ; cd "$1" && find . -type f -exec shasum -a 256 {} +; cd "$1" && find . -type f -perm -u+x | sed 's/^/exec /') | sort > "$2"; }
lst "$AA" "$W/a.lst"; lst "$BC" "$W/b.lst"
say "app: $(du -sm "$AA" | cut -f1) MB in A, $(du -sm "$BC" | cut -f1) MB in B; links $(grep -c ^link "$W/a.lst" || true) and $(grep -c ^link "$W/b.lst" || true); list $(wc -l < "$W/a.lst") and $(wc -l < "$W/b.lst") lines"
diff "$W/a.lst" "$W/b.lst" > "$OUT/apps.diff" && say "the two apps are equal" || { say "differences: $(wc -l < "$OUT/apps.diff") lines"; sed -n 1,40p "$OUT/apps.diff" | cut -c1-220 | tee -a "$GITHUB_STEP_SUMMARY"; }
du -sm "$AA"/Contents/Frameworks/* | tee -a "$GITHUB_STEP_SUMMARY"; for f in "$AA"/Contents/Frameworks/*.framework; do n=$(basename "$f" .framework); say "$n: $(lipo -archs "$f/Versions/A/$n" 2>/dev/null || echo '?')"; done
for x in "$AA" "$BC"; do say "codesign: $(codesign --verify --deep --strict --verbose=1 "$x" 2>&1 | tr '\n' ';' | sed "s#$W##g" | cut -c1-400)"
  n=$(defaults read "$x/Contents/Info" CFBundleExecutable); ("$x/Contents/MacOS/$n" > "$W/app.log" 2>&1 & p=$!; sleep 12; kill -0 $p 2>/dev/null && echo alive >> "$W/app.log"; kill $p 2>/dev/null; true); say "start: $(tr '\n' ';' < "$W/app.log" | cut -c1-500)"; done
python3 "$AB" --name macos-dbg-edit-tree --pairs 10 --warmup 1 --prep-a "python3 $W/edit.py $BASE" --a "bash $W/b.sh a" --prep-b "python3 $W/edit.py $BASE" --b "bash $W/b.sh b"
for i in 1 2; do for s in a b; do python3 "$W/edit.py" "$BASE"; try bash "$W/b.sh" $s --profile="$OUT/$s-$i.json.gz"; python3 "$W/prof.py" "$OUT/$s-$i.json.gz" "$s run $i" | tee -a "$GITHUB_STEP_SUMMARY" || true; done; done
# where today's two actions spend their time: the same steps by hand on the app of A
for i in 1 2 3; do python3 - "$AA" "$W" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import os, shutil, subprocess, sys, time
app, w = sys.argv[1:]; t = {}
def run(n, *c, cwd=None):
    s = time.time(); r = subprocess.run(c, cwd=cwd, capture_output=True); t[n] = time.time() - s
    if r.returncode: print(n, "failed", r.stderr[-300:])
z = w + "/s.zip"; d = w + "/s"; shutil.rmtree(d, True); os.path.exists(z) and os.remove(z)
run("zip -0", "zip", "-0", "-qXyr", z, os.path.basename(app), cwd=os.path.dirname(app)); os.mkdir(d); run("unzip", "unzip", "-qq", z, "-d", d)
a = os.path.join(d, os.path.basename(app))
for f in sorted(os.listdir(a + "/Contents/Frameworks")): run("codesign " + f, "codesign", "--force", "--sign", "-", a + "/Contents/Frameworks/" + f)
run("codesign app", "codesign", "--force", "--sign", "-", a); run("codesign --verify", "codesign", "--verify", "--deep", a); run("clone", "cp", "-cR", a, w + "/s/clone")
print("by hand: " + ", ".join(f"{k} {v:.2f} s" for k, v in t.items()))
P
done
bash "$W/b.sh" a --subcommands=pretty_print > "$OUT/sub.log" 2>&1 || true
