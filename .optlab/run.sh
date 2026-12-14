#!/usr/bin/env bash
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
tools macho_edit xtool_pack
cd "$BASE/rules_flutter"
bazel build "${BZ[@]}" @flutter_ios_engine//:Flutter_xcframework_debug @flutter_macos_engine//:engine_debug_library
EXT="$(bazel info output_base)/external"
XI=$(ls -d "$EXT"/*flutter_ios_engine_debug/Flutter.xcframework | head -1)
find -L "$EXT" -maxdepth 6 -name "FlutterMacOS*framework" -prune -exec du -sm {} + || true
XM=$(bazel cquery "${BZ[@]}" --output=files @flutter_macos_engine//:engine_debug_library 2>/dev/null | sed -nE 's#^(.*FlutterMacOS\.(xc)?framework).*#\1#p' | sort -u | sed -n 1p); XM="$(bazel info execution_root)/$XM"; ls -la "$XM" || true
K=$(find -L "$EXT" -name "*.dill" -printf "%s %p\n" 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2 || true)
say "kernel stand-in: ${K##*/} $(stat -Lc %s "$K") bytes; engines: iOS $(du -Lsm "$XI" | cut -f1) MB (all slices), macOS $(du -Lsm "$XM" | cut -f1) MB"
mkdir -p "$W/fa"; for i in $(seq 200); do head -c 20000 /dev/urandom > "$W/fa/asset$i.png"; done
printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleName</key><string>App</string></dict></plist>' > "$W/Info.plist"
M="$W/a/macho_edit"
"$M" stub --output "$W/stub" --arch arm64 --platform iossim --min-os 13.0 --install-name @rpath/App.framework/App
"$M" assemble-macos-framework --binary "$W/stub" --info-plist "$W/Info.plist" --assets "$W/fa" --kernel-blob "$K" --output-dir "$W/stage" --output-zip "$W/App.framework.zip"
mkdir -p "$W/App.framework"; cp -rL "$W/fa" "$W/App.framework/flutter_assets"; cp -L "$K" "$W/App.framework/flutter_assets/kernel_blob.bin"; cp "$W/stub" "$W/App.framework/App"; cp "$W/Info.plist" "$W/App.framework/"
MAC="bundle --platform macos --app-name Runner --bundle-id com.example.app --executable $W/stub --minimum-os-version 10.15 --framework $W/App.framework.zip --framework $XM --temp-dir $W/t --output-app-dir $W/x.app"
IOS="bundle --platform ios_sim --app-name Runner --bundle-id com.example.app --executable $W/stub --minimum-os-version 13.0 --framework $W/App.framework --framework $XI --temp-dir $W/t --output-app-dir $W/x.app"
"$W/a/xtool_pack" $MAC --output-archive "$W/a/m.zip"; cp -a "$W/x.app" "$W/a/m.app"
"$W/b/xtool_pack" $MAC --output-archive "$W/b/m.zip"; cp -a "$W/x.app" "$W/b/m.app"
"$W/b/xtool_pack" $MAC --store-archive --output-archive "$W/b/ms.zip"
diff -r "$W/a/m.app" "$W/b/m.app"; say "macOS: output app directories identical"
"$W/a/xtool_pack" $IOS --output-archive "$W/a/i.ipa"; "$W/b/xtool_pack" $IOS --output-archive "$W/b/i.ipa"; "$W/b/xtool_pack" $IOS --store-archive --output-archive "$W/b/is.ipa"
cmp "$W/a/i.ipa" "$W/b/i.ipa"; say "iOS: .ipa byte-identical without --store-archive"
python3 -I - "$W/a/m.zip" "$W/b/m.zip" "$W/b/ms.zip" "$W/a/i.ipa" "$W/b/is.ipa" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import sys, zipfile, collections, os
Z = [zipfile.ZipFile(p) for p in sys.argv[1:]]
for p, z in zip(sys.argv[1:], Z):
    c = collections.defaultdict(lambda: [0, 0, 0])
    for i in z.infolist(): t = c[i.filename.split("/")[0]]; t[0] += 1; t[1] += i.file_size; t[2] += i.compress_size
    print(f"- {p[-8:]}: {os.path.getsize(p)} bytes; top level: " + "; ".join(f"{k}: {v[0]} entries, {v[1]} bytes, {v[2]} in the archive" for k, v in c.items()))
def same(x, y, pre):
    a = {i.filename: i for i in x.infolist() if i.filename.startswith(pre)}; b = {i.filename: i for i in y.infolist()}
    assert a.keys() == b.keys(), a.keys() ^ b.keys()
    for k in a: assert x.read(k) == y.read(k) and a[k].external_attr == b[k].external_attr, k
    return len(a)
print("- macOS: entries under Runner.app equal in names, bytes and modes, A vs B:", same(Z[0], Z[1], "Runner.app/"), "and A vs B stored:", same(Z[0], Z[2], "Runner.app/"))
print("- iOS: entries equal, A vs B stored:", same(Z[3], Z[4], "Payload/"))
P
python3 "$AB" --name xtool-macos-no-duplicate --pairs 10 --a "$W/a/xtool_pack $MAC --output-archive $W/o.zip" --b "$W/b/xtool_pack $MAC --output-archive $W/o.zip"
python3 "$AB" --name xtool-macos-no-duplicate-vs-stored --pairs 10 --a "$W/b/xtool_pack $MAC --output-archive $W/o.zip" --b "$W/b/xtool_pack $MAC --store-archive --output-archive $W/o.zip"
python3 "$AB" --name xtool-ios-deflate-vs-stored --pairs 10 --a "$W/a/xtool_pack $IOS --output-archive $W/o.ipa" --b "$W/b/xtool_pack $IOS --store-archive --output-archive $W/o.ipa"
for s in "a/xtool_pack $MAC" "b/xtool_pack $MAC" "b/xtool_pack $MAC --store-archive" "a/xtool_pack $IOS" "b/xtool_pack $IOS --store-archive"; do /usr/bin/time -f "peak %M KB: ${s%% --app-name*} ${s##*x.app}" $W/$s --output-archive "$W/o.zip" 2>&1 | tee -a "$GITHUB_STEP_SUMMARY"; done
ttest //flutter/private/tools:xtool_pack_test //flutter/private/tools:native_exe_output_test $(cd "$HEAD/rules_flutter" && bazel query 'kind(test, //flutter/private/tools:all)' 2>/dev/null | grep -i zip) 2>&1 | tee "$OUT/test.log" | tail -15
say "$(grep -E '^Executed|PASSED|FAILED' "$OUT/test.log" | tr '\n' ';')"
