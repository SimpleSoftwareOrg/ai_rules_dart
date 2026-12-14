#!/usr/bin/env bash
# The xtool backend as a user has it: is the runner compiled, and does the real zsign sign what the rules give it?
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" E="$HEAD/rules_flutter/e2e/hello_world"; mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
bz() { (cd "$E"; bazel "$@"); }

setup() {
  git clone -q --branch v1.1.3 --depth 1 https://github.com/zhlynn/zsign.git "$W/zs" || git clone -q --depth 1 https://github.com/zhlynn/zsign.git "$W/zs"
  say "zsign $(git -C "$W/zs" rev-parse --short=12 HEAD) $(git -C "$W/zs" describe --tags --always)"
  dpkg -s libssl-dev pkg-config >/dev/null 2>&1 || { sudo apt-get update -q >/dev/null; last 2 sudo apt-get install -yq libssl-dev pkg-config; }
  last 3 env -i PATH=/usr/bin:/bin HOME="$W" make -C "$W/zs/build/linux" -j4
  Z=$(find "$W/zs" -type f -name zsign -perm -u+x | sed -n 1p); "$Z" -v || true
  # ad hoc (-a), so that no certificate is needed; everything else is what the rule passes
  printf '#!/bin/bash\nexec %s -a "$@" >&2\n' "$Z" > "$E/zsign.sh"; chmod +x "$E/zsign.sh"
  # the real linker's main executable, with room after its load commands
  command -v ld64.lld >/dev/null || { sudo apt-get update -q >/dev/null; last 2 sudo apt-get install -yq lld; }
  LLD=$(command -v ld64.lld || ls /usr/lib/llvm-*/bin/ld64.lld | tail -1); CC=$(command -v clang || ls /usr/bin/clang-* | tail -1)
  echo 'int main(){return 0;}' > "$W/main.c"
  for p in ios macos; do
    "$CC" -target arm64-apple-$p$([[ $p == ios ]] && echo 14.0 || echo 11.0) -ffreestanding -c -o "$W/main-$p.o" "$W/main.c"
    "$LLD" -arch arm64 -platform_version $p 14.0 17.0 -execute -e _main -headerpad 0x1000 -adhoc_codesign -o "$E/real_runner_$p.bin" "$W/main-$p.o"
  done
  # what the backend asks a user to take away
  rm -f "$E"/ios/Runner/Base.lproj/*.storyboard "$E"/macos/Runner/Base.lproj/MainMenu.xib
  # an SDK bundle that is configured but empty, and a Swift toolchain whose compiler leaves a trace
  for s in iPhoneOS iPhoneSimulator MacOSX; do mkdir -p "$W/darwin.artifactbundle/$s.sdk"; echo '{}' > "$W/darwin.artifactbundle/$s.sdk/SDKSettings.json"; done
  mkdir -p "$W/swift/usr/bin"; printf '#!/bin/bash\necho "swiftc was called: $*" >&2\nexit 1\n' > "$W/swift/usr/bin/swiftc"; chmod +x "$W/swift/usr/bin/swiftc"
  cat >> "$E/MODULE.bazel" <<M

flutter.darwin_sdk(
    path = "$W/darwin.artifactbundle",
    swift_toolchain_path = "$W/swift",
)
M
  cat >> "$E/BUILD.bazel" <<'B'

load(":xt.bzl", "xt")

xt()
B
  cat > "$E/xt.bzl" <<'B'
load("@rules_flutter//flutter:ios.bzl", "flutter_ios_app")
load("@rules_flutter//flutter:macos.bzl", "flutter_macos_app")
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")

_IOS = dict(app_icons = [], application = ":hello_world_app", backend = "xtool", bundle_id = "com.example.helloworld", entitlements = False, require_sdk = True)
_MAC = dict(app_icons = [], application = ":hello_world_app", backend = "xtool", bundle_id = "com.example.helloworld", require_sdk = True)

def xt():
    sh_binary(name = "zsign", srcs = ["zsign.sh"])
    flutter_ios_app(name = "xt_ios_unsigned", signing = False, **_IOS)
    flutter_ios_app(name = "xt_ios_signed", zsign = ":zsign", **_IOS)
    flutter_ios_app(name = "xt_ios_signed_real_runner", executable = "real_runner_ios.bin", zsign = ":zsign", **_IOS)
    flutter_macos_app(name = "xt_macos_unsigned", **_MAC)
    flutter_macos_app(name = "xt_macos_signed", zsign = ":zsign", **_MAC)
    flutter_macos_app(name = "xt_macos_signed_real_runner", executable = "real_runner_macos.bin", zsign = ":zsign", **_MAC)
B
  grep -q '"rules_shell"' "$E/MODULE.bazel" || printf '\nbazel_dep(name = "rules_shell", version = "0.6.1")\n' >> "$E/MODULE.bazel"
}
cat > "$W/macho.py" <<'P'
import struct, sys
b = open(sys.argv[1], "rb").read(); n, size = struct.unpack_from("<II", b, 16); o = 32; seen = []; first = len(b)
names = {0x19: "LC_SEGMENT_64", 2: "LC_SYMTAB", 0xb: "LC_DYSYMTAB", 0x32: "LC_BUILD_VERSION", 0x1b: "LC_UUID", 0x8000001c: "LC_RPATH", 0xc: "LC_LOAD_DYLIB", 0x80000028: "LC_MAIN", 0x1d: "LC_CODE_SIGNATURE", 5: "LC_UNIXTHREAD", 0xe: "LC_LOAD_DYLINKER"}
for _ in range(n):
    c, s = struct.unpack_from("<II", b, o); seen.append(names.get(c, hex(c))); o += s
t = b[o:]; pad = len(t) - len(t.lstrip(b"\0"))
print(len(b), "bytes; load commands:", ", ".join(seen)); print("zero bytes after the load commands:", pad); print("entry point:", "yes" if "LC_MAIN" in seen or "LC_UNIXTHREAD" in seen else "none")
print("text in the file:", t[pad:].split(b"\0")[0][:1500].decode(errors="replace"))
P
build() { # NAME: says whether it builds, keeps the log
  local rc=0; bz build -c dbg --verbose_failures --sandbox_debug --color=no --curses=no "//:$1" > "$OUT/$1.log" 2>&1 || rc=$?
  say "build //:$1: exit code $rc"; [ "$rc" = 0 ] || { grep -nE 'zsign|Error|ERROR|LoadCommands|Info.plist|ProcessException|swiftc' "$OUT/$1.log" | cut -c1-600 | sed -n 1,30p; echo ...; tail -60 "$OUT/$1.log" | cut -c1-1200; }
  return 0
}
unsigned() { build xt_ios_unsigned; build xt_macos_unsigned; bz build -c dbg //:xt_ios_unsigned > "$W/l" 2>&1 || { tail -100 "$W/l"; return 1; }; }
stub() {
  # the source of the app's runner is no Swift any more
  echo 'this is not Swift {{{ and no compiler would take it' > "$E/ios/Runner/AppDelegate.swift"
  echo 'this is not Swift {{{ and no compiler would take it' > "$E/macos/Runner/AppDelegate.swift"
  for p in ios macos; do
    build xt_${p}_unsigned; tail -5 "$OUT/xt_${p}_unsigned.log"
    f=$(bz cquery -c dbg --output=files --output_groups=runner_binary //:xt_${p}_unsigned 2>/dev/null | tail -1); say "$p runner with a broken AppDelegate.swift:"
    bz build -c dbg --output_groups=runner_binary //:xt_${p}_unsigned > "$W/l" 2>&1 || { tail -50 "$W/l"; return 1; }
    python3 "$W/macho.py" "$E/$f" | tee -a "$GITHUB_STEP_SUMMARY"
  done
  say "the action that compiles the runner:"; bz aquery -c dbg 'mnemonic("FlutterXtoolRunner", deps(//:xt_ios_unsigned))' --output=text > "$OUT/aquery.txt" 2> "$W/l" || { tail -50 "$W/l"; return 1; }
  sed -n '/Command Line/,$p' "$OUT/aquery.txt" | cut -c1-260 | sed -n 1,60p | tee -a "$GITHUB_STEP_SUMMARY"
  say "--swiftc in it: $(grep -c -- '--swiftc' "$OUT/aquery.txt" || true), --sdk-root: $(grep -c -- '--sdk-root' "$OUT/aquery.txt" || true)"
  git -C "$HEAD" checkout -q -- rules_flutter/e2e/hello_world/ios/Runner/AppDelegate.swift rules_flutter/e2e/hello_world/macos/Runner/AppDelegate.swift
}
signed() { for t in xt_ios_signed xt_ios_signed_real_runner xt_macos_signed xt_macos_signed_real_runner; do build $t; done; }
writable() { # the same targets, with a zsign that first makes the staged files writable: what is left then
  Z=$(find "$W/zs" -type f -name zsign -perm -u+x | sed -n 1p)
  printf '#!/bin/bash\nls -l "${@: -1}"/Frameworks/App.framework/App "${@: -1}"/*signed* >&2\n[ "$(uname)" = Linux ] && /bin/chmod -R u+w "${@: -1}"\nexec %s -a "$@" >&2\n' "$Z" > "$E/zsign.sh"; cat "$E/zsign.sh"
  for t in xt_ios_signed xt_ios_signed_real_runner xt_macos_signed_real_runner; do build $t; grep -nE "r-xr-xr-x|SignFile|Skipping|free space|Signed" "$OUT/$t.log" || true; cp "$OUT/$t.log" "$OUT/$t-writable.log"; done
  z=$(bz cquery -c dbg --output=files //:xt_ios_signed_real_runner 2>/dev/null | tail -1); ls -l "$E/$z" && unzip -l "$E/$z" | grep -E "CodeResources|signed" || true
}
section setup setup
section signed signed setup
section writable writable setup
finish
