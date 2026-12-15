#!/bin/bash
# Lab shim in place of flutter_tester (run.sh installs it with @SIDE@ @REAL@ @K@ @ST@ filled in). It keeps the first kernel,
# argv and environment of each test, then runs the real tester as $K/mode says: plain/capture as given, xk with the other
# side's kernel of the same test (and that harness's port variable), fc with stock's FONTCONFIG_FILE, lang with stock's LANG, nofc without FONTCONFIG_FILE.
side=@SIDE@; real=@REAL@; K=@K@; ST=@ST@
mode=$(cat "$K/mode" 2> /dev/null || echo plain)
args=("$@"); last=$((${#args[@]} - 1)); dill="${args[$last]}"
if [ "$side" = rules ]; then t=$(basename "${FLUTTER_TEST_FILE:-unknown}" .dart)
else t=$(grep -o -m1 'g_[0-9]*_test\.dart' "${dill%.dill}" 2> /dev/null | head -1); t=${t%.dart}; [ -n "$t" ] || t=unknown; fi
mkdir -p "$K/$side"
if [ "$mode" = capture ] && [ ! -e "$K/$side/$t.dill" ]; then
  cp "$dill" "$K/$side/$t.dill"; { printf '%s\n' "$@"; echo ---; env | sort; } > "$K/$side/$t.cmd"
  [ -z "${FONTCONFIG_FILE:-}" ] || cp "$FONTCONFIG_FILE" "$K/fonts.conf"
  [ "$side" != stock ] || echo "${LANG:-}" > "$K/lang"
fi
echo "$side $mode $t" >> "$K/calls.log"
case "$side:$mode" in
  rules:xk) args[$last]="$K/stock/$t.dill"; export SERVER_PORT="$FLUTTER_TEST_HARNESS_PORT" ;;
  stock:xk) args[$last]="$K/rules/$t.dill"; export FLUTTER_TEST_HARNESS_PORT="$SERVER_PORT" FLUTTER_TEST_FILE="$ST/test/g/$t.dart" FLUTTER_TEST_PATH="test/g/$t.dart" ;;
  stock:xm) args[$last]="$K/merged/$t.dill"; export FLUTTER_TEST_HARNESS_PORT="$SERVER_PORT" FLUTTER_TEST_FILE="$ST/test/g/$t.dart" FLUTTER_TEST_PATH="test/g/$t.dart" ;;
  rules:xm) args[$last]="$K/merged/$t.dill" ;;
  *:cmp) export LAB_LOCAL_CMP=1 ;;
  rules:fc) export FONTCONFIG_FILE="$K/fonts.conf" ;;
  rules:lang) export LANG="$(cat "$K/lang")" ;;
  stock:nofc) unset FONTCONFIG_FILE ;;
esac
exec "$real" "${args[@]}"
