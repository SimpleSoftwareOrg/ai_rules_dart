#!/usr/bin/env bash
# shellcheck disable=SC2034
# Shared helpers for the iOS container proof scripts. Sourced by each sN.sh.
# Keep this file compatible with the bash 3.2 that macOS ships.

# Keep this sentence identical in README.md "Mounts" and in s1's failure.
MOUNTS_CURE='Mounts: the Mac engine must share/mount the Xcode.app folder read-only and the repository writable (Docker Desktop shares /Users, /Volumes, /private, /tmp, not /Applications). Colima: colima stop && colima start --cpu 4 --memory 6 --disk 40 --mount "<Xcode.app path>" --mount "<repository path>:w". Docker Desktop: Settings > Resources > File Sharing, add both folders. OrbStack: Settings > File Sharing, add both folders. Podman: podman machine stop && podman machine set --volume "<Xcode.app path>" --volume "<repository path>" && podman machine start.'

step_init() {
  STEP=$1
  SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  KIT=$SCRIPT_DIR
  OUT=${OUT:-$KIT/out}
  STEP_DIR=$OUT/$STEP
  mkdir -p "$STEP_DIR"
  LOG=$STEP_DIR/$STEP.log
  : > "$LOG"
  exec 3>&1
  exec >>"$LOG" 2>&1
  if [ -d /opt/llvm-darwin/bin ]; then
    PATH=/opt/llvm-darwin/bin:$PATH
    export PATH
  fi
  XTL_XCODE_APP=${XTL_XCODE_APP:-/opt/Xcode.app}
  export XTL_XCODE_APP
  XCODE_APP=$XTL_XCODE_APP
  printf '== %s\n' "$STEP"
}

one_line() {
  tr '\r\n' '  ' | sed 's/  */ /g'
}

die() {
  local message
  message=$(printf '%s' "${1:-failed}" | one_line)
  printf 'FAIL %s: %s\n' "$STEP" "$message" >&3
  exit 1
}

ok() {
  local message
  message=$(printf '%s' "$1" | one_line)
  printf 'ok %s: %s\n' "$STEP" "$message" >&3
}

run() {
  local out_file="$STEP_DIR/.last-command"
  local rc line
  printf '+ %s\n' "$*"
  if "$@" >"$out_file" 2>&1; then
    cat "$out_file"
    rm -f "$out_file"
    return 0
  else
    rc=$?
    cat "$out_file"
  fi
  line=$(grep -m1 -Ei '(^|[^[:alpha:]])(error|fatal|failed|failure|cannot|can.t|unable|not found|no such|missing)' "$out_file" || true)
  if [ -z "$line" ]; then
    line=$(tail -n 1 "$out_file")
  fi
  rm -f "$out_file"
  die "${line:-exit $rc}"
}

require_container() {
  if [ "${IN_IOS_CONTAINER:-}" != 1 ]; then
    die "run this inside the container with: ./box.sh bash $STEP.sh"
  fi
}

require_mac() {
  if [ "$(uname -s)" != Darwin ]; then
    die "this step runs on the Mac outside the container (it needs simctl)"
  fi
}

find_sdk() {
  local dir latest
  dir="$XCODE_APP/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs"
  [ -d "$dir" ] || return 1
  latest=$(find "$dir" -maxdepth 1 -type d -name 'iPhoneSimulator*.sdk' -print 2>/dev/null | sort -V | tail -n 1 || true)
  [ -n "$latest" ] || return 1
  printf '%s\n' "$latest"
}

sdk_version() {
  local sdk=$1 ver base json plist
  json="$sdk/SDKSettings.json"
  plist="$sdk/SDKSettings.plist"
  if [ -f "$json" ]; then
    ver=$(grep -o '"Version"[[:space:]]*:[[:space:]]*"[0-9][0-9.]*"' "$json" 2>/dev/null | head -n 1 | sed 's/.*"\([0-9][0-9.]*\)"$/\1/' || true)
  else
    ver=
  fi
  if [ -z "$ver" ] && [ -f "$plist" ]; then
    ver=$(tr -d '\r\n' < "$plist" | grep -o '<key>Version</key>[[:space:]]*<string>[0-9][0-9.]*</string>' | head -n 1 | sed 's/.*<string>\([0-9][0-9.]*\)<\/string>.*/\1/' || true)
  fi
  if [ -z "$ver" ]; then
    base=$(basename "$sdk")
    ver=${base#iPhoneSimulator}
    ver=${ver%.sdk}
    case "$ver" in
      ''|*[!0-9.]*) ver="" ;;
    esac
  fi
  [ -n "$ver" ] || return 1
  printf '%s\n' "$ver"
}

is_macho_arm64() {
  local file=$1 magic cpu
  [ -f "$file" ] || return 1
  magic=$(od -An -tx1 -N 4 "$file" | tr -d ' \n') || return 1
  [ "$magic" = "cffaedfe" ] || return 1
  cpu=$(od -An -tx1 -j 4 -N 4 "$file" | tr -d ' \n') || return 1
  [ "$cpu" = "0c000001" ] || return 1
  return 0
}

has_code_signature() {
  local file=$1 magic ncmds off i cmd cmdsize
  [ -f "$file" ] || return 1
  magic=$(od -An -tx1 -N 4 "$file" | tr -d ' \n') || return 1
  [ "$magic" = "cffaedfe" ] || return 1
  ncmds=$(od -An -tu4 -j 16 -N 4 "$file" | tr -d ' \n') || return 1
  case "$ncmds" in ''|*[!0-9]*) return 1 ;; esac
  off=32
  i=0
  while [ "$i" -lt "$ncmds" ]; do
    cmd=$(od -An -tu4 -j "$off" -N 4 "$file" | tr -d ' \n') || return 1
    cmdsize=$(od -An -tu4 -j $((off + 4)) -N 4 "$file" | tr -d ' \n') || return 1
    case "$cmdsize" in ''|*[!0-9]*|0) return 1 ;; esac
    if [ "$cmd" = "29" ]; then
      return 0
    fi
    off=$((off + cmdsize))
    i=$((i + 1))
  done
  return 1
}

check_app_bundle() {
  local app=$1 exe=$2 sb
  BUNDLE_ERR=
  if [ ! -d "$app" ]; then
    BUNDLE_ERR="missing app bundle $app"
    return 1
  fi
  if [ ! -f "$app/Info.plist" ]; then
    BUNDLE_ERR="missing $app/Info.plist"
    return 1
  fi
  if [ ! -f "$app/$exe" ]; then
    BUNDLE_ERR="missing $app/$exe"
    return 1
  fi
  if [ ! -x "$app/$exe" ]; then
    BUNDLE_ERR="$app/$exe is not executable"
    return 1
  fi
  if ! is_macho_arm64 "$app/$exe"; then
    BUNDLE_ERR="$app/$exe is not an arm64 Mach-O binary"
    return 1
  fi
  if ! has_code_signature "$app/$exe"; then
    BUNDLE_ERR="$app/$exe has no LC_CODE_SIGNATURE"
    return 1
  fi
  if grep -q '<key>UIMainStoryboardFile</key>' "$app/Info.plist" || grep -q '<key>UISceneStoryboardFile</key>' "$app/Info.plist"; then
    BUNDLE_ERR="Info.plist names a storyboard"
    return 1
  fi
  if ! grep -q '<key>UILaunchScreen</key>' "$app/Info.plist"; then
    BUNDLE_ERR="Info.plist has no UILaunchScreen"
    return 1
  fi
  if ! grep -q '<key>CFBundleIdentifier</key>' "$app/Info.plist" || ! grep -q '<key>CFBundleExecutable</key>' "$app/Info.plist"; then
    BUNDLE_ERR="Info.plist lacks CFBundleIdentifier or CFBundleExecutable"
    return 1
  fi
  sb=$(find "$app" \( -name '*.storyboard' -o -name '*.storyboardc' \) -print -quit)
  if [ -n "$sb" ]; then
    BUNDLE_ERR="bundle still contains a storyboard: $sb"
    return 1
  fi
  return 0
}

check_flutter_bundle() {
  local app=$1 f
  check_app_bundle "$app" Runner || return 1
  for f in \
    Frameworks/Flutter.framework/Flutter \
    Frameworks/Flutter.framework/Info.plist \
    Frameworks/App.framework/App \
    Frameworks/App.framework/Info.plist \
    Frameworks/App.framework/flutter_assets/kernel_blob.bin \
    Frameworks/App.framework/flutter_assets/vm_snapshot_data \
    Frameworks/App.framework/flutter_assets/isolate_snapshot_data; do
    if [ ! -f "$app/$f" ]; then
      BUNDLE_ERR="missing $app/$f"
      return 1
    fi
  done
  if [ ! -s "$app/Frameworks/App.framework/flutter_assets/kernel_blob.bin" ]; then
    BUNDLE_ERR="kernel_blob.bin is empty"
    return 1
  fi
  # vm_snapshot_data only has to be there: Flutter itself ships it with 0 bytes.
  if [ ! -s "$app/Frameworks/App.framework/flutter_assets/isolate_snapshot_data" ]; then
    BUNDLE_ERR="isolate_snapshot_data is empty"
    return 1
  fi
  if [ ! -f "$app/Frameworks/App.framework/flutter_assets/AssetManifest.bin" ] && [ ! -f "$app/Frameworks/App.framework/flutter_assets/AssetManifest.json" ]; then
    BUNDLE_ERR="flutter_assets has no AssetManifest"
    return 1
  fi
  if ! is_macho_arm64 "$app/Frameworks/Flutter.framework/Flutter"; then
    BUNDLE_ERR="Flutter.framework/Flutter is not arm64"
    return 1
  fi
  if ! has_code_signature "$app/Frameworks/Flutter.framework/Flutter"; then
    BUNDLE_ERR="Flutter.framework/Flutter has no code signature"
    return 1
  fi
  if ! is_macho_arm64 "$app/Frameworks/App.framework/App"; then
    BUNDLE_ERR="App.framework/App is not arm64"
    return 1
  fi
  if ! has_code_signature "$app/Frameworks/App.framework/App"; then
    BUNDLE_ERR="App.framework/App has no code signature"
    return 1
  fi
  if [ ! -f "$app/Frameworks/App.framework/flutter_assets/assets/stage_clean.txt" ]; then
    BUNDLE_ERR="hello_world asset assets/stage_clean.txt is missing"
    return 1
  fi
  return 0
}

write_s5_info_plist() {
  cat <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>ColorSim</string>
  <key>CFBundleExecutable</key>
  <string>ColorApp</string>
  <key>CFBundleIdentifier</key>
  <string>com.example.colorsim</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>ColorApp</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>iPhoneSimulator</string>
  </array>
  <key>LSRequiresIPhoneOS</key>
  <true/>
  <key>MinimumOSVersion</key>
  <string>15.0</string>
  <key>UIDeviceFamily</key>
  <array>
    <integer>1</integer>
    <integer>2</integer>
  </array>
  <key>UIApplicationSceneManifest</key>
  <dict>
    <key>UIApplicationSupportsMultipleScenes</key>
    <false/>
    <key>UISceneConfigurations</key>
    <dict>
      <key>UIWindowSceneSessionRoleApplication</key>
      <array>
        <dict>
          <key>UISceneClassName</key>
          <string>UIWindowScene</string>
          <key>UISceneConfigurationName</key>
          <string>Default Configuration</string>
          <key>UISceneDelegateClassName</key>
          <string>ColorApp.SceneDelegate</string>
        </dict>
      </array>
    </dict>
  </dict>
  <key>UIApplicationSupportsIndirectInputEvents</key>
  <true/>
  <key>UILaunchScreen</key>
  <dict/>
  <key>UISupportedInterfaceOrientations</key>
  <array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
</dict>
</plist>
PLIST
}

write_s7_info_plist() {
  cat <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CADisableMinimumFrameDurationOnPhone</key>
  <true/>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>FlutterBox</string>
  <key>CFBundleExecutable</key>
  <string>Runner</string>
  <key>CFBundleIdentifier</key>
  <string>com.example.flutterbox</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Runner</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>iPhoneSimulator</string>
  </array>
  <key>LSRequiresIPhoneOS</key>
  <true/>
  <key>MinimumOSVersion</key>
  <string>15.0</string>
  <key>UIDeviceFamily</key>
  <array>
    <integer>1</integer>
    <integer>2</integer>
  </array>
  <key>UIApplicationSceneManifest</key>
  <dict>
    <key>UIApplicationSupportsMultipleScenes</key>
    <false/>
    <key>UISceneConfigurations</key>
    <dict>
      <key>UIWindowSceneSessionRoleApplication</key>
      <array>
        <dict>
          <key>UISceneClassName</key>
          <string>UIWindowScene</string>
          <key>UISceneConfigurationName</key>
          <string>Default Configuration</string>
          <key>UISceneDelegateClassName</key>
          <string>Runner.SceneDelegate</string>
        </dict>
      </array>
    </dict>
  </dict>
  <key>UIApplicationSupportsIndirectInputEvents</key>
  <true/>
  <key>UILaunchScreen</key>
  <dict/>
  <key>UISupportedInterfaceOrientations</key>
  <array>
    <string>UIInterfaceOrientationPortrait</string>
    <string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string>
  </array>
</dict>
</plist>
PLIST
}

write_app_framework_plist() {
  cat <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>App</string>
  <key>CFBundleIdentifier</key>
  <string>io.flutter.flutter.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>App</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
</dict>
</plist>
PLIST
}

sim_find_device() {
  local dev
  if [ -n "${SIM_DEVICE:-}" ]; then
    # A name or a UDID; simctl itself takes both, but the steps compare UDIDs.
    dev=$(xcrun simctl list devices available 2>/dev/null | grep -F -e "    $SIM_DEVICE (" -e "($SIM_DEVICE)" | sed -En 's/.*\(([0-9A-F-]{36})\) \((Booted|Shutdown)\).*/\1/p' | head -n 1 || true)
    [ -n "$dev" ] || return 1
    printf '%s\n' "$dev"
    return 0
  fi
  dev=$(xcrun simctl list devices booted 2>/dev/null | grep 'iPhone' | sed -En 's/.*\(([0-9A-F-]{36})\) \((Booted|Shutdown)\).*/\1/p' | head -n 1 || true)
  if [ -z "$dev" ]; then
    dev=$(xcrun simctl list devices available 2>/dev/null | grep 'iPhone' | sed -En 's/.*\(([0-9A-F-]{36})\) \((Booted|Shutdown)\).*/\1/p' | head -n 1 || true)
  fi
  [ -n "$dev" ] || return 1
  printf '%s\n' "$dev"
}

sim_boot() {
  local dev=$1
  if ! xcrun simctl list devices booted 2>/dev/null | grep -q "$dev"; then
    xcrun simctl boot "$dev" >>"$LOG" 2>&1 || true
  fi
  if ! xcrun simctl list devices booted 2>/dev/null | grep -q "$dev"; then
    return 1
  fi
  xcrun simctl bootstatus "$dev" -b >>"$LOG" 2>&1
}

sample_png_at() {
  local png=$1 tmp=$2 xf=$3 yf=$4
  local dims w h x y off b g r crop one bmp
  mkdir -p "$tmp"
  crop="$tmp/crop.png"
  one="$tmp/one.png"
  bmp="$tmp/one.bmp"
  dims=$(sips -g pixelWidth -g pixelHeight "$png" 2>/dev/null) || return 1
  w=$(printf '%s\n' "$dims" | awk '/pixelWidth:/ { print $2 }')
  h=$(printf '%s\n' "$dims" | awk '/pixelHeight:/ { print $2 }')
  case "$w" in ''|*[!0-9]*) return 1 ;; esac
  case "$h" in ''|*[!0-9]*) return 1 ;; esac
  x=$(awk -v w="$w" -v f="$xf" 'BEGIN { printf "%d", w * f - 20 }')
  y=$(awk -v h="$h" -v f="$yf" 'BEGIN { printf "%d", h * f - 20 }')
  [ "$x" -lt 0 ] && x=0
  [ "$y" -lt 0 ] && y=0
  sips -c 40 40 --cropOffset "$y" "$x" "$png" --out "$crop" >/dev/null 2>&1 || return 1
  sips -z 1 1 "$crop" --out "$one" >/dev/null 2>&1 || return 1
  sips -s format bmp "$one" --out "$bmp" >/dev/null 2>&1 || return 1
  off=$(od -An -tu4 -j 10 -N 4 "$bmp" | tr -d ' \n') || return 1
  case "$off" in ''|*[!0-9]*) return 1 ;; esac
  b=$(od -An -tu1 -j "$off" -N 1 "$bmp" | tr -d ' \n') || return 1
  g=$(od -An -tu1 -j $((off + 1)) -N 1 "$bmp" | tr -d ' \n') || return 1
  r=$(od -An -tu1 -j $((off + 2)) -N 1 "$bmp" | tr -d ' \n') || return 1
  printf '%s %s %s\n' "$r" "$g" "$b"
}

sample_png_center() {
  sample_png_at "$1" "$2/center" 0.50 0.50
}

# Returns 0 when two sampled points differ, 1 when all are one flat colour,
# and 2 when a point could not be sampled.
png_has_contrast() {
  local png=$1 tmp=$2 first="" color spec xf yf
  for spec in "0.50 0.50" "0.50 0.12" "0.25 0.30" "0.75 0.70" "0.50 0.85"; do
    xf=${spec% *}
    yf=${spec#* }
    if ! color=$(sample_png_at "$png" "$tmp/$xf-$yf" "$xf" "$yf"); then
      return 2
    fi
    printf 'sample %s,%s: rgb(%s)\n' "$xf" "$yf" "$(printf '%s' "$color" | tr ' ' ',')"
    if [ -z "$first" ]; then
      first=$color
    else
      if awk -v a="$first" -v b="$color" 'BEGIN { split(a, x, " "); split(b, y, " "); d1 = x[1] - y[1]; if (d1 < 0) d1 = -d1; d2 = x[2] - y[2]; if (d2 < 0) d2 = -d2; d3 = x[3] - y[3]; if (d3 < 0) d3 = -d3; exit !(d1 > 12 || d2 > 12 || d3 > 12) }'; then
        return 0
      fi
    fi
  done
  return 1
}

# Installs APP in the simulator, starts it, and asks for Flutter's first frame and a picture with contrast.
prove_flutter_app() {
  local app=$1 id=$2 exe=$3 DEV DATA MARKER PNG DIMS rc i
  DEV=$(sim_find_device) || die "no iPhone simulator device; install a runtime with: xcodebuild -downloadPlatform iOS"
  sim_boot "$DEV" || die "could not boot simulator $DEV"

  xcrun simctl uninstall "$DEV" "$id" >>"$LOG" 2>&1 || true
  run xcrun simctl install "$DEV" "$app"
  DATA=$(xcrun simctl get_app_container "$DEV" "$id" data 2>>"$LOG") || die "cannot locate the app data container"
  MARKER="$DATA/Documents/first-frame.txt"
  [ ! -e "$MARKER" ] || die "stale marker exists before launch: $MARKER"
  xcrun simctl terminate "$DEV" "$id" >>"$LOG" 2>&1 || true
  run xcrun simctl launch "$DEV" "$id"

  i=0
  while [ ! -f "$MARKER" ] && [ "$i" -lt 150 ]; do
    i=$((i + 1))
    sleep 0.2
  done
  if [ ! -f "$MARKER" ]; then
    xcrun simctl spawn "$DEV" log show --last 2m --style compact --predicate "process == \"$exe\"" > "$STEP_DIR/simulator.log" 2>&1 || true
    die "Flutter did not report its first rendered frame (no $MARKER)"
  fi

  PNG="$STEP_DIR/screenshot.png"
  run xcrun simctl io "$DEV" screenshot "$PNG"
  [ -s "$PNG" ] || die "screenshot is empty; picture: $PNG"
  rc=0
  png_has_contrast "$PNG" "$STEP_DIR/sample" || rc=$?
  if [ "$rc" -eq 1 ]; then
    die "screenshot is one flat colour of an empty window; picture: $PNG"
  elif [ "$rc" -ne 0 ]; then
    die "could not sample screenshot points; picture: $PNG"
  fi
  DIMS=$(sips -g pixelWidth -g pixelHeight "$PNG" 2>>"$LOG" | tr '\n' ' ')

  ok "$id started on $DEV; Flutter reported its first frame; picture has contrast; $DIMS"
}
