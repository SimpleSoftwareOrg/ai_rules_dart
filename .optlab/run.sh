#!/usr/bin/env bash
# Clean-up: the xtool stub runner uses the load-command builders of macho_parse.dart instead of its own copies.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
tools xtool_pack macho_edit
mkdir -p "$W/Foo.framework" "$W/FlutterMacOS.framework"; echo x > "$W/Foo.framework/Foo"; echo x > "$W/FlutterMacOS.framework/FlutterMacOS"
echo 'int main(){return 0;}' > "$W/main.m"
n=0
for p in ios ios_sim macos; do for a in arm64 x86_64; do for v in 13.0 14 10.15.7; do for x in "" "--framework $W/Foo.framework --framework $W/FlutterMacOS.framework --sdk-framework UIKit --sdk-framework CoreFoundation --sdk-dylib sqlite3 --sdk-dylib libz"; do
  for s in a b; do "$W/$s/xtool_pack" compile-runner --platform $p --arch $a --app-name Runner --minimum-os-version $v --source "$W/main.m" $x --output "$W/$s/r"; done
  cmp "$W/a/r" "$W/b/r"; n=$((n + 1))
  # the bundler appends the missing LC_RPATHs to an executable without them
  "$W/a/macho_edit" stub --output "$W/nr" --arch $a --platform iossim --min-os 13.0 --install-name @rpath/App.framework/App
  for s in a b; do "$W/$s/xtool_pack" bundle --platform $p --app-name Runner --bundle-id com.example.app --executable "$W/nr" --minimum-os-version $v --framework "$W/Foo.framework" --temp-dir "$W/t" --output-app-dir "$W/$s/x.app" --output-archive "$W/$s/x.zip"; done
  cmp "$W/a/x.zip" "$W/b/x.zip"; diff -r "$W/a/x.app" "$W/b/x.app"
done; done; done; done
say "$n stub runners and $n bundles with appended rpaths: byte-identical; last runner $(stat -c %s "$W/a/r") bytes, sha256 $(sha256sum "$W/b/r" | cut -c1-16)"
for s in a b; do say "$s: xtool_pack $(stat -c %s "$W/$s/xtool_pack") bytes"; done
ttest //flutter/private/tools:xtool_pack_test //flutter/private/tools:macho_edit_test //flutter/private/tools:macho_section_type_test //flutter/private/tools:macho_fat_archive_test //flutter/private/tools:native_exe_output_test 2>&1 | tee "$OUT/test.log" | tail -20
(cd "$HEAD/rules_flutter" && bazel build "${BZ[@]}" --output_groups=+dart_analyze //flutter/private/tools:xtool_pack //flutter/private/tools:macho_edit)
say "$(grep -E '^Executed|FAILED' "$OUT/test.log" | tr '\n' ';')"
git -C "$HEAD" diff --stat "$(git -C "$BASE" rev-parse HEAD)" -- rules_flutter | cat
