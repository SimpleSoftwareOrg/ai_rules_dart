#!/usr/bin/env bash
# Signed xtool bundles with the real zsign (ad-hoc, so that two runs can be compared).
# A = main: xtool_pack hashes every file into CodeResources before zsign. B = it leaves that to zsign. C = main with the faster digests of #362.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
tools macho_edit xtool_pack
(cd "$BASE" && git checkout -q origin/optlab/L6/sha256 -- rules_flutter/flutter/private/tools/{sha256,xtool_hash,macho_codesign,macho_stub}.dart && cd rules_flutter && bazel build "${BZ[@]}" //flutter/private/tools:xtool_pack && mkdir -p "$W/c" && cp -L bazel-bin/flutter/private/tools/xtool_pack "$W/c/" 2>/dev/null || cp -L "$(bazel cquery "${BZ[@]}" --output=files //flutter/private/tools:xtool_pack 2>/dev/null | sed -n 1p)" "$W/c/xtool_pack"; git -C "$BASE" checkout -q HEAD -- rules_flutter)
if cmp -s "$W/a/xtool_pack" "$W/c/xtool_pack"; then echo "C is the same tool as A"; exit 1; fi
# zsign from source, without this job's environment
git clone -q --depth 1 https://github.com/zhlynn/zsign.git "$W/zs"; say "zsign $(git -C "$W/zs" rev-parse --short=12 HEAD)"
dpkg -s libssl-dev pkg-config >/dev/null 2>&1 || { sudo apt-get update -q >/dev/null; sudo apt-get install -yq libssl-dev pkg-config >/dev/null; }
env -i PATH=/usr/bin:/bin HOME="$W" make -C "$W/zs/build/linux" -j4 > "$OUT/zsign-build.log" 2>&1 || { tail -30 "$OUT/zsign-build.log"; exit 1; }
Z=$(find "$W/zs" -type f -name zsign -perm -u+x | sed -n 1p); "$Z" -v || true
printf '#!/bin/sh\nexec %s -a "$@" >&2\n' "$Z" > "$W/zsign"; chmod +x "$W/zsign"
cd "$BASE/rules_flutter"; bazel build "${BZ[@]}" @flutter_ios_engine//:Flutter_xcframework_debug @flutter_macos_engine//:engine_debug_library
EXT="$(bazel info output_base)/external"; XI=$(ls -d "$EXT"/*flutter_ios_engine_debug/Flutter.xcframework | sed -n 1p)
XM="$(bazel info execution_root)/$(bazel cquery "${BZ[@]}" --output=files @flutter_macos_engine//:engine_debug_library 2>/dev/null | sed -nE 's#^(.*FlutterMacOS\.(xc)?framework).*#\1#p' | sort -u | sed -n 1p)"
K=$(find -L "$EXT" -name "*.dill" -printf "%s %p\n" 2>/dev/null | sort -rn | sed -n 1p | cut -d' ' -f2 || true); say "kernel stand-in: ${K##*/} $(stat -Lc %s "$K") bytes"
mkdir -p "$W/fa"; for i in $(seq 200); do head -c 20000 /dev/urandom > "$W/fa/asset$i.png"; done
printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict><key>CFBundleExecutable</key><string>App</string><key>CFBundleIdentifier</key><string>io.flutter.flutter.app</string><key>CFBundleName</key><string>App</string><key>CFBundlePackageType</key><string>FMWK</string><key>CFBundleVersion</key><string>1.0</string><key>CFBundleShortVersionString</key><string>1.0</string></dict></plist>' > "$W/Info.plist"
sed "s#FMWK#APPL#; s#>App<#>Runner<#g; s#io.flutter.flutter.app#com.example.app#" "$W/Info.plist" > "$W/AppInfo.plist"; cat "$W/AppInfo.plist"
echo 'int main(){return 0;}' > "$W/main.m"
# real Mach-O files with room for a signature, from the linker of LLVM (the stub runner of xtool_pack has 64 bytes after its load commands, too few for zsign)
command -v ld64.lld >/dev/null || sudo apt-get install -yq lld >/dev/null 2>&1 || { sudo apt-get update -q >/dev/null; sudo apt-get install -yq lld >/dev/null; }
LLD=$(command -v ld64.lld || ls /usr/lib/llvm-*/bin/ld64.lld | tail -1); CC=$(command -v clang || ls /usr/bin/clang-* | tail -1); echo "$LLD $CC"
for p in ios macos; do
  "$CC" -target arm64-apple-$p$([[ $p == ios ]] && echo 13.0 || echo 11.0) -ffreestanding -c -x c -o "$W/main-$p.o" "$W/main.m"
  "$LLD" -arch arm64 -platform_version $p 13.0 17.0 -execute -e _main -headerpad 0x1000 -adhoc_codesign -o "$W/runner-$p" "$W/main-$p.o"
  "$LLD" -arch arm64 -platform_version $p 13.0 17.0 -dylib -install_name @rpath/App.framework/App -headerpad 0x1000 -adhoc_codesign -o "$W/stub-$p" "$W/main-$p.o"
done; ls -la "$W"/runner-* "$W"/stub-*
F="$W/App.framework"; mkdir -p "$F"; cp -rL "$W/fa" "$F/flutter_assets"; cp -L "$K" "$F/flutter_assets/kernel_blob.bin"; cp "$W/stub-ios" "$F/App"; cp "$W/Info.plist" "$F/"; chmod -R u+w "$F"
"$W/a/macho_edit" assemble-macos-framework --binary "$W/stub-macos" --info-plist "$W/Info.plist" --assets "$W/fa" --kernel-blob "$K" --output-dir "$W/stage" --output-zip "$W/App.framework.zip"
IOS="bundle --info-plist $W/AppInfo.plist --platform ios --app-name Runner --bundle-id com.example.app --executable $W/runner-ios --minimum-os-version 13.0 --framework $F --framework $XI --temp-dir $W/t --output-app-dir $W/x.app --zsign $W/zsign"
MAC="bundle --info-plist $W/AppInfo.plist --platform macos --app-name Runner --bundle-id com.example.app --executable $W/runner-macos --minimum-os-version 13.0 --framework $W/App.framework.zip --framework $XM --temp-dir $W/t --output-app-dir $W/x.app --zsign $W/zsign"
one() { mkdir -p "$W/cwd"; (cd "$W/cwd" && rm -rf .zsign_cache && "$W/$1/xtool_pack" $2 --output-archive "$W/$1/$3" && rm -rf "$W/$1/$3.app" && cp -a "$W/x.app" "$W/$1/$3.app"); }
set +e
for m in IOS MAC; do for s in a b; do one $s "${!m}" $m > "$OUT/$m-$s.log" 2>&1; say "$m $s: exit code $?, archive $(stat -c %s "$W/$s/$m") bytes"; tail -5 "$OUT/$m-$s.log" | cut -c1-300; done
  cmp "$W/a/$m" "$W/b/$m" && say "$m: signed archives byte-identical"; diff -rq "$W/a/$m.app" "$W/b/$m.app" | sed -n 1,20p | tee -a "$GITHUB_STEP_SUMMARY"
  find "$W/b/$m.app" -name CodeResources | sed "s#$W/##" | while read -r f; do echo "$f: $(grep -c '<key>hash2</key>' "$W/$f") sealed files, in A $(grep -c '<key>hash2</key>' "$W/a/${f#b/}")"; done | tee -a "$GITHUB_STEP_SUMMARY"
done
[[ -s "$W/a/IOS" && -s "$W/b/IOS" ]] || { tail -60 "$OUT/IOS-a.log"; exit 1; }
# an action that runs unsandboxed leaves zsign's cache in its working directory: change an asset and bundle again in the same directory
cd "$W/cwd"; for s in a b; do rm -rf .zsign_cache; "$W/$s/xtool_pack" $IOS --output-archive "$W/$s/1" >/dev/null; echo changed > "$F/flutter_assets/asset1.png"; "$W/$s/xtool_pack" $IOS --output-archive "$W/$s/2" >/dev/null; ls .zsign_cache 2>/dev/null | wc -l; rm -rf .zsign_cache; "$W/$s/xtool_pack" $IOS --output-archive "$W/$s/3" >/dev/null; cp "$W/fa/asset1.png" "$F/flutter_assets/asset1.png"; done
cmp "$W/a/2" "$W/b/2" && cmp "$W/b/2" "$W/b/3" && say "second bundle in the same directory after an asset edit: A, B and B from a clean directory byte-identical"
set -e; [[ -s "$W/b/IOS" ]] || { cat "$OUT/IOS-b.log"; exit 1; }
python3 "$AB" --name zsign-ios --pairs 10 --prep-a "rm -rf $W/cwd/.zsign_cache" --a "cd $W/cwd && $W/a/xtool_pack $IOS --output-archive $W/o.ipa" --prep-b "rm -rf $W/cwd/.zsign_cache" --b "cd $W/cwd && $W/b/xtool_pack $IOS --output-archive $W/o.ipa"
python3 "$AB" --name zsign-ios-after-362 --pairs 10 --prep-a "rm -rf $W/cwd/.zsign_cache" --a "cd $W/cwd && $W/c/xtool_pack $IOS --output-archive $W/o.ipa" --prep-b "rm -rf $W/cwd/.zsign_cache" --b "cd $W/cwd && $W/b/xtool_pack $IOS --output-archive $W/o.ipa"
ttest --skip_incompatible_explicit_targets //flutter/private/tools:xtool_pack_test //flutter/private/tools:native_exe_output_test $(cd "$HEAD/rules_flutter"; bazel query 'filter("macos_framework_layout|xtool", tests(//flutter/tests:all))' 2>/dev/null) 2>&1 | tee "$OUT/zsign-test.log" | tail -30
say "$(grep -E '^Executed|FAILED' "$OUT/zsign-test.log" | tr '\n' ';')"
git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" -- rules_flutter | cat
