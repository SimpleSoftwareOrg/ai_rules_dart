#!/usr/bin/env bash
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
tools macho_edit xtool_pack
# 1. patch of an ad-hoc signed 24 MB dylib, without and with the symbol strip
python3 "$HEAD/.optlab/mkmacho.py" "$W/App" 24 100000 | tee -a "$GITHUB_STEP_SUMMARY"
P="patch --input $W/App --platform ios --min-os 13.0 --sdk-version 13.0 --install-name @rpath/App.framework/App"
for s in a b; do "$W/$s/macho_edit" $P --output "$W/$s/App"; "$W/$s/macho_edit" $P --strip-symbols --output "$W/$s/AppS"; done
cmp "$W/a/App" "$W/b/App"; cmp "$W/a/AppS" "$W/b/AppS"; say "patch outputs byte-identical ($(stat -c %s "$W/a/App"), stripped $(stat -c %s "$W/a/AppS") bytes)"
python3 "$AB" --name patch-resign-24MB --pairs 12 --a "$W/a/macho_edit $P --output $W/o" --b "$W/b/macho_edit $P --output $W/o"
python3 "$AB" --name patch-strip-resign-24MB --pairs 12 --a "$W/a/macho_edit $P --strip-symbols --output $W/o" --b "$W/b/macho_edit $P --strip-symbols --output $W/o"
# 2. xtool bundle, signed: the real debug engine and a kernel
cd "$BASE/rules_flutter"
bazel build "${BZ[@]}" @flutter_ios_engine//:Flutter_xcframework_debug @flutter_ios_engine//:Flutter_xcframework
EXT="$(bazel info output_base)/external"
for x in $(ls -d "$EXT"/*flutter_ios_engine*/Flutter.xcframework); do say "$x $(du -sm "$x" | cut -f1) MB"; done
XC=$(ls -d "$EXT"/*flutter_ios_engine_debug/Flutter.xcframework | head -1)
find -L "$EXT" -name "*.dill" -size +5M -printf "%s %p\n" 2>/dev/null | sort -rn | head -5 || true
K=$(find -L "$EXT" -name "*.dill" -printf "%s %p\n" 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2 || true)
[[ -n "$K" ]] || { head -c 40000000 /dev/urandom | base64 > "$W/k.dill"; K="$W/k.dill"; }
say "kernel: $K $(stat -Lc %s "$K") bytes"
mkdir -p "$W/fa"; for i in $(seq 200); do head -c 20000 /dev/urandom > "$W/fa/asset$i.png"; done
cp "$BASE/rules_flutter/flutter/private/tools/plist_info.dart" "$W/Info.plist"
"$W/a/macho_edit" stub --output "$W/stub" --arch arm64 --platform iossim --min-os 13.0 --install-name @rpath/App.framework/App
"$W/a/macho_edit" assemble-macos-framework --binary "$W/stub" --info-plist "$W/Info.plist" --assets "$W/fa" --kernel-blob "$K" --output-dir "$W/stage" --output-zip "$W/App.framework.zip"
printf '#!/bin/sh\nexit 0\n' > "$W/zsign"; chmod +x "$W/zsign"
X="bundle --platform ios_sim --app-name Runner --bundle-id com.example.app --executable $W/stub --minimum-os-version 13.0 --framework $W/App.framework.zip --framework $XC --temp-dir $W/t --output-app-dir $W/x.app"
for s in a b; do
  "$W/$s/xtool_pack" $X --output-archive "$W/$s/u.ipa"; "$W/$s/xtool_pack" $X --zsign "$W/zsign" --output-archive "$W/$s/s.ipa"
done
cmp "$W/a/u.ipa" "$W/b/u.ipa"; cmp "$W/a/s.ipa" "$W/b/s.ipa"; say "archives byte-identical: unsigned $(stat -c %s "$W/a/u.ipa"), signed $(stat -c %s "$W/a/s.ipa")"
python3 -I - "$W/a/u.ipa" <<'P' | tee -a "$GITHUB_STEP_SUMMARY"
import sys, zipfile, collections
z = zipfile.ZipFile(sys.argv[1]); n = collections.Counter(); c = collections.Counter(); f = collections.Counter()
for i in z.infolist(): t = i.filename.split("/")[0]; n[t] += i.file_size; c[t] += i.compress_size; f[t] += 1
for t in n: print(f"top-level entry {t}: {f[t]} entries, {n[t]} bytes, {c[t]} compressed")
P
python3 "$AB" --name xtool-bundle-signed --pairs 10 --a "$W/a/xtool_pack $X --zsign $W/zsign --output-archive $W/o.ipa" --b "$W/b/xtool_pack $X --zsign $W/zsign --output-archive $W/o.ipa"
ttest //flutter/private/tools:sha256_test //flutter/private/tools:macho_edit_test //flutter/private/tools:xtool_pack_test //flutter/private/tools:native_exe_output_test //flutter/private/tools:macho_section_type_test //flutter/private/tools:macho_payload_floor_test 2>&1 | tee "$OUT/test.log" | tail -15
say "$(grep -E '^Executed|PASSED|FAILED' "$OUT/test.log" | tr '\n' ';')"
