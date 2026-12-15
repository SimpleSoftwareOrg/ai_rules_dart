#!/usr/bin/env bash
# lines.sh OUT: for each Flutter line's Dart SDK, a small Dart program compiled to wasm three ways at -O2 and -O0: `dart compile
# wasm` (dartdev, what stock runs), the compiler snapshot as the rules call it today (A), and as the fix calls it (B). Sizes, cmp.
set -euo pipefail
out="$1"; mkdir -p "$out"; cd "$out"
cat > hello.dart <<'D'
import 'dart:js_interop';
@JS('console.log') external void log(JSString s);
class Point { final int x, y; const Point(this.x, this.y); @override String toString() => 'Point($x, $y)'; }
void main(List<String> args) { final p = <Point>[for (var i = 0; i < 10; i++) Point(i, i * i)]; log('hello ${p.join(',')} ${p.length}'.toJS); }
D
for spec in 3.44.8:0cd610717bde95fd88343c64f81c11ba4e5c0010 3.47.7:deb287481e3ce9468f3434937ced4240a70539ca 3.50.1:4d35714800b9266b6693a58e1225ecd7e9e45ed7; do
  v=${spec%%:*}; rev=${spec#*:}; d="$out/sdk-$v"
  curl -sSfL -o "$d.zip" "https://storage.googleapis.com/flutter_infra_release/flutter/$rev/dart-sdk-linux-x64.zip"; unzip -q -o "$d.zip" -d "$d"
  S="$d/dart-sdk"; echo "== Flutter $v: $("$S/bin/dart" --version 2>&1)"
  "$S/bin/dartaotruntime" "$S/bin/snapshots/dart2wasm_product.snapshot" --help 2>&1 | grep -E -A2 "phases|optimization-level|strip-wasm|wasm-opt|^ *-O" | head -30 || true
  P="--platform=$S/lib/_internal/dart2wasm_platform.dill"
  for o in 2 0; do
    F="$([ $o = 2 ] && echo "--strip-wasm --minify" || echo "--no-strip-wasm --no-minify") --no-source-maps" # the rules' flags per mode
    "$S/bin/dart" compile wasm -O$o $F -o "$out/$v-O$o-dartdev.wasm" hello.dart > /dev/null
    "$S/bin/dartaotruntime" "$S/bin/snapshots/dart2wasm_product.snapshot" "$P" --wasm-opt="$S/bin/utils/wasm-opt" -O$o $F hello.dart "$out/$v-O$o-A.wasm" > "$out/err" 2>&1 || { echo "A -O$o failed"; tail -5 "$out/err"; }
    "$S/bin/dartaotruntime" "$S/bin/snapshots/dart2wasm_product.snapshot" "$P" --wasm-opt="$S/bin/utils/wasm-opt" --optimization-level=$o $([ $o != 0 ] && echo --phases=cfe,tfa,codegen,opt) $F hello.dart "$out/$v-O$o-B.wasm" > "$out/err" 2>&1 || { echo "B -O$o failed"; tail -5 "$out/err"; }
    for k in dartdev A B; do f="$out/$v-O$o-$k.wasm"; printf '| %s | -O%s | %s | %s | %s | %s |\n' "$v" "$o" "$k" "$([ -f "$f" ] && stat -c %s "$f" || echo -)" "$(cmp -s "$f" "$out/$v-O$o-dartdev.wasm" && echo "same as dartdev" || echo differs)" "$(cmp -s "$f" "$out/$v-O$o-A.wasm" && echo "same as A" || echo "differs from A")"; done
  done
  rm -rf "$d" "$d.zip"
done
