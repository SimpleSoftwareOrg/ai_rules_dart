#!/usr/bin/env bash
# L7 loops: the Android edit loops on main, release and debug, as tables of "edit -> actions that re-ran -> which of them
# left their outputs as they were"; the clean build's phases; what the release APK and AAB hold.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900

check() {
  python3 -m py_compile "$L/editlog.py" "$L/prof.py"; bash -n "$HEAD/.optlab/loops.sh"
  test -f "$BASE/rules_flutter/e2e/android_plugins/android/app/src/main/kotlin/dev/rdf/counter/MainActivity.kt"
}
release() { ONE_ROUND=1 bash "$HEAD/.optlab/loops.sh" release "-c opt //:app_release_apk //:app_release_bundle"; }
debug() { bash "$HEAD/.optlab/loops.sh" debug "-c dbg //:app //:app_apk"; }
sizes() {
  cd "$BASE/rules_flutter/e2e/android_plugins"
  python3 - bazel-bin/app_release_apk.apk bazel-bin/app_release_bundle.aab bazel-bin/app_apk.apk <<'P'
import sys, zipfile, os, collections
for f in sys.argv[1:]:
    if not os.path.exists(f): print("missing", f); continue
    z = zipfile.ZipFile(f); c = collections.defaultdict(lambda: [0, 0, 0])
    for i in z.infolist():
        n = i.filename; parts = n.split("/")
        k = "/".join(parts[:3]) if "lib/" in n else ("dex" if n.endswith(".dex") else "/".join(parts[:2]) if len(parts) > 1 else n)
        r = c[k]; r[0] += 1; r[1] += i.file_size; r[2] += i.compress_size
    print(f"#### {f}: {os.path.getsize(f)} bytes, {len(z.infolist())} entries\n\n| group | entries | bytes | stored bytes |\n|---|---|---|---|")
    for k, r in sorted(c.items(), key=lambda x: -x[1][2])[:30]: print(f"| {k} | {r[0]} | {r[1]} | {r[2]} |")
    print()
P
}

smoke check
section release release
section sizes sizes release
section debug debug
finish
