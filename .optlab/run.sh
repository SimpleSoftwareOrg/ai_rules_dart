#!/usr/bin/env bash
# Which Flutter engine archives an iOS build with plugins fetches, and which engine binary its app gets, by mode; main against this branch. Analysis on Linux, nothing is built.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out"
prepare() {
  for s in "$BASE" "$HEAD"; do d="$s/rules_flutter/e2e/ios_spm_model"
    cp -R "$s/rules_flutter/e2e/ios_pods/linux_analysis" "$d/"; grep linux_analysis "$s/rules_flutter/e2e/ios_pods/.bazelrc" >> "$d/.bazelrc"
    cat >> "$d/BUILD.bazel" <<'B'

load("@bazel_skylib//rules:write_file.bzl", "write_file")
write_file(name = "placeholder_profile", out = "placeholder.mobileprovision", content = [])
flutter_ios_app(name = "app_dev", application = ":app_flutter", bundle_id = "dev.rdf.iosSpmModel", features = ["disable_legacy_signing"], provisioning_profile = ":placeholder.mobileprovision", resources = ["ios/Flutter/AppFrameworkInfo.plist"])
B
  done
}
case_() { # SIDE MODE FLAGS...: fresh output base and caches
  local side="$1" mode="$2" ws o; shift 2; ws="$([ "$side" = base ] && echo "$BASE" || echo "$HEAD")/rules_flutter/e2e/ios_spm_model"; o="$RUNNER_TEMP/$side-$mode"
  cd "$ws"; B=(bazel --output_base="$o/ob"); F=(--repository_cache="$o/rc" --config=linux_analysis --color=no --curses=no "$@")
  "${B[@]}" build --nobuild "${F[@]}" > "$OUT/$side-$mode.log" 2>&1 || { tail -60 "$OUT/$side-$mode.log"; return 1; }
  local t="${*: -1}"; set -- "${@:1:$#-1}"
  "${B[@]}" aquery --repository_cache="$o/rc" --config=linux_analysis "$@" "mnemonic('ImportedDynamicFrameworkProcessor', $t)" > "$OUT/$side-$mode.aquery" 2>/dev/null
  echo "### $side $mode: $(grep -E 'Analyzed' "$OUT/$side-$mode.log" | sed 's/.*(//')"
  echo "engine repositories fetched:"; ls "$o/ob/external" | grep -E '^ai_rules_flutter.*(ios_engine|_profile)' | grep -v marker | while read -r r; do echo "  $r $(du -sLm "$o/ob/external/$r" | cut -f1) MB"; done
  echo "archives in the repository cache: $(find "$o/rc/content_addressable" -name file -size +1M -exec ls -l {} + | awk '{n++; s+=$5} END {printf "%d of more than 1 MB, %.1f MB", n, s/1e6}')"
  echo "engine binaries given to the framework processor, last one wins:"; grep -A1 -E -- '--framework_binary' "$OUT/$side-$mode.aquery" | grep Flutter || echo "  (none found)"; echo "  --framework_file arguments: $(grep -c -- '--framework_file' "$OUT/$side-$mode.aquery")"
  bazel --output_base="$o/ob" shutdown
}
dbg_sim() { case_ "$1" dbg-sim -c dbg //:app; }
dbg_dev() { case_ "$1" dbg-device -c dbg --ios_multi_cpus=arm64 //:app_dev; }
rel_dev() { case_ "$1" release-device -c opt --ios_multi_cpus=arm64 //:app_dev; }
pro_dev() { case_ "$1" profile-device -c opt --ios_multi_cpus=arm64 --@rules_flutter//flutter:profile //:app_dev; }
for s in base head; do for c in dbg_sim dbg_dev rel_dev pro_dev; do eval "${s}_$c() { $c $s; }"; done; done
compare() { cd "$RUNNER_TEMP"; R=$(find base-release-device/ob/external base-profile-device/ob/external base-dbg-sim/ob/external -path '*Flutter.framework/Flutter' -not -path '*/dSYMs/*' | sort -u); echo "$R" | while read -r f; do echo "$(sha256sum "$f" | cut -c1-16) $(stat -c %s "$f") ${f#*external/}"; done; find . -maxdepth 6 -name 'Headers' -path '*Flutter.framework*' -path '*ob/external*' | while read -r d; do echo "$(cat "$d"/* | sha256sum | cut -c1-16) headers ${d#*external/}"; done | sort -u; }
tests() { cd "$HEAD/rules_flutter"; last 12 bazel --output_base="$RUNNER_TEMP/obt" test --color=no --curses=no //flutter/tests:apple_shared_engine_test //flutter/tests:apple_objc_deps_test; }
section prepare prepare
for s in base head; do for c in dbg_sim rel_dev pro_dev dbg_dev; do section ${s}_$c ${s}_$c prepare; done; done
section compare compare base_dbg_sim
section tests tests
finish
