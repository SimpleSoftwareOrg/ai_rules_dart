#!/usr/bin/env bash
# Checks the Mac this kit needs. Installs nothing; prints one command per missing item.
set -u

START_COLIMA=0
for arg in "$@"; do
  case "$arg" in
    --start-colima) START_COLIMA=1 ;;
    -h|--help)
      printf 'usage: %s [--start-colima]\n' "$0"
      exit 0
      ;;
    *)
      printf 'doctor.sh: unknown option: %s\n' "$arg" >&2
      exit 2
      ;;
  esac
done

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=$(cd "$SCRIPT_DIR/../../.." && pwd -P)
MOUNT_IMAGE='busybox:1.37.0@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028'

STATUS=0
ok() {
  printf 'ok   %s\n' "$*"
}
bad() {
  printf 'FAIL %s\n' "$*"
  STATUS=1
}
next() {
  printf '     run: %s\n' "$*"
}

if [ "$(uname -s 2>/dev/null || true)" != Darwin ]; then
  bad "not macOS; this kit needs a Mac with Apple silicon"
  exit 1
fi
ok "macOS $(sw_vers -productVersion 2>/dev/null || printf 'unknown')"

ARCH=$(uname -m)
if [ "$ARCH" = arm64 ]; then
  ok "Apple chip ($ARCH)"
else
  bad "not an Apple chip ($ARCH)"
  next "use a Mac with Apple silicon"
fi

XCODE_APP=""
DEV_DIR=$(xcode-select -p 2>/dev/null || true)
if [ -z "$DEV_DIR" ] || [ ! -d "$DEV_DIR" ]; then
  bad "Xcode is not selected"
  if [ -d /Applications/Xcode.app ]; then
    XCODE_APP=/Applications/Xcode.app
    next "sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  else
    next 'open "https://developer.apple.com/download/all/?q=Xcode"'
  fi
else
  XCODE_APP=$(cd "$DEV_DIR/../.." && pwd -P)
  XCODE_LINE=$(xcodebuild -version 2>/dev/null | head -n 1 || true)
  if [ -z "$XCODE_LINE" ]; then
    bad "xcodebuild failed with $DEV_DIR selected"
    next "sudo xcodebuild -license accept"
  else
    XCODE_VERSION=${XCODE_LINE#Xcode }
    XCODE_MAJOR=${XCODE_VERSION%%.*}
    case "$XCODE_MAJOR" in
      ''|*[!0-9]*) XCODE_MAJOR=0 ;;
    esac
    if [ "$XCODE_MAJOR" -ge 27 ]; then
      ok "$XCODE_LINE at $DEV_DIR"
    else
      bad "Xcode version is $XCODE_VERSION; xtool 2 beta needs Xcode 27.x"
      next 'open "macappstore://apps.apple.com/app/xcode/id497799835"'
    fi
  fi
fi

RUNTIMES=$(xcrun simctl list runtimes 2>/dev/null || true)
IOS_RUNTIME=$(printf '%s\n' "$RUNTIMES" | grep -E '^iOS [0-9]' | tail -n 1 || true)
if [ -n "$IOS_RUNTIME" ]; then
  ok "simulator runtime: $IOS_RUNTIME"
else
  bad "no iOS simulator runtime is installed"
  next "xcodebuild -downloadPlatform iOS"
fi

COLIMA_CMD=""
if command -v colima >/dev/null 2>&1; then
  COLIMA_CMD=$(command -v colima)
elif [ -x /opt/homebrew/bin/colima ]; then
  COLIMA_CMD=/opt/homebrew/bin/colima
elif [ -x /usr/local/bin/colima ]; then
  COLIMA_CMD=/usr/local/bin/colima
fi

colima_exec() {
  local args=(start --cpu 4 --memory 6 --disk 40)
  if [ -n "$XCODE_APP" ] && [ -d "$XCODE_APP" ]; then
    args+=(--mount "$XCODE_APP")
  fi
  args+=(--mount "$REPO_DIR:w")
  "$COLIMA_CMD" "${args[@]}"
}

colima_text() {
  local cmd=${COLIMA_CMD:-colima}
  local text="$cmd start --cpu 4 --memory 6 --disk 40"
  if [ -n "$XCODE_APP" ] && [ -d "$XCODE_APP" ]; then
    text="$text --mount \"$XCODE_APP\""
  fi
  text="$text --mount \"$REPO_DIR:w\""
  printf '%s\n' "$text"
}

mount_cure() {
  local xc=${XCODE_APP:-/Applications/Xcode.app}
  case "$ENGINE_KIND" in
    Colima)
      next "colima stop && colima start --cpu 4 --memory 6 --disk 40 --mount \"$xc\" --mount \"$REPO_DIR:w\""
      ;;
    "Docker Desktop")
      next "Docker Desktop: Settings > Resources > File Sharing, add \"$xc\" and \"$REPO_DIR\" (Docker Desktop shares /Users, /Volumes, /private, /tmp, not /Applications)"
      ;;
    OrbStack)
      next "OrbStack: Settings > File Sharing, add \"$xc\" and \"$REPO_DIR\""
      ;;
    Podman)
      next "podman machine stop && podman machine set --volume \"$xc\" --volume \"$REPO_DIR\" && podman machine start"
      ;;
    *)
      next "share \"$xc\" read-only and \"$REPO_DIR\" writable with the container engine"
      ;;
  esac
}

if [ "$START_COLIMA" = 1 ]; then
  if [ -z "$COLIMA_CMD" ]; then
    bad "--start-colima: Colima is not installed"
    next "brew install colima docker"
  elif "$COLIMA_CMD" status >/dev/null 2>&1; then
    ok "Colima is already running"
  elif [ -z "$XCODE_APP" ] || [ ! -d "$XCODE_APP" ]; then
    bad "--start-colima: Xcode.app is missing, so its read-only mount cannot be added"
    next 'open "https://developer.apple.com/download/all/?q=Xcode"'
  else
    printf 'starting Colima with 4 CPUs, 6 GiB memory, 40 GiB disk and explicit mounts\n'
    if colima_exec; then
      ok "Colima started (4 CPUs, 6 GiB memory, 40 GiB disk, Xcode read-only, repository writable)"
    else
      bad "Colima did not start"
      next "$(colima_text)"
    fi
  fi
fi

ENGINE_BIN=""
ENGINE_KIND=""
ENGINE_LABEL=""
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  ENGINE_BIN=docker
  if [ -n "$COLIMA_CMD" ] && "$COLIMA_CMD" status >/dev/null 2>&1; then
    ENGINE_KIND=Colima
  elif [ -d /Applications/Docker.app ]; then
    ENGINE_KIND="Docker Desktop"
  elif [ -d /Applications/OrbStack.app ]; then
    ENGINE_KIND=OrbStack
  else
    ENGINE_KIND=Docker
  fi
  DOCKER_VERSION=$(docker version --format '{{.Server.Version}}' 2>/dev/null || true)
  ENGINE_LABEL="$ENGINE_KIND ${DOCKER_VERSION:-daemon}"
elif command -v podman >/dev/null 2>&1 && podman info >/dev/null 2>&1; then
  ENGINE_BIN=podman
  ENGINE_KIND=Podman
  ENGINE_LABEL=$(podman --version 2>/dev/null || printf 'Podman')
fi

if [ -n "$ENGINE_LABEL" ]; then
  ok "container engine: $ENGINE_LABEL"
  if [ -n "$XCODE_APP" ] && [ -d "$XCODE_APP" ]; then
    if "$ENGINE_BIN" run --rm --platform linux/arm64 \
        -v "$XCODE_APP:/Xcode:ro" \
        -v "$REPO_DIR:/repo:ro" \
        "$MOUNT_IMAGE" sh -c 'test -d /Xcode/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs && test -d /repo' >/dev/null 2>&1; then
      ok "container sees Xcode's simulator platform and the repository"
    else
      bad "container cannot see Xcode's simulator platform at $XCODE_APP or the repository at $REPO_DIR"
      mount_cure
    fi
  fi
else
  bad "no running container engine (Colima, Docker Desktop, OrbStack or Podman)"
  if [ -d /Applications/Docker.app ]; then
    next "open -a Docker"
  elif [ -d /Applications/OrbStack.app ]; then
    next "open -a OrbStack"
  elif [ -n "$COLIMA_CMD" ]; then
    next "$(colima_text)"
  elif command -v brew >/dev/null 2>&1; then
    next "brew install colima docker"
  else
    next "install Docker Desktop, OrbStack, Colima or Podman"
  fi
fi

MEM_BYTES=$(sysctl -n hw.memsize 2>/dev/null || printf '0')
PAGE_SIZE=$(sysctl -n hw.pagesize 2>/dev/null || printf '16384')
VM_STAT=$(vm_stat 2>/dev/null || true)
FREE_PAGES=$(printf '%s\n' "$VM_STAT" | awk '
  /Pages free:/ { gsub(/\./, "", $3); free += $3 }
  /Pages inactive:/ { gsub(/\./, "", $3); inactive += $3 }
  END { print free + inactive }
')
FREE_PAGES=${FREE_PAGES:-0}
FREE_BYTES=$((FREE_PAGES * PAGE_SIZE))
TOTAL_GIB=$(awk -v b="$MEM_BYTES" 'BEGIN { printf "%.1f", b / 1073741824 }')
FREE_GIB=$(awk -v b="$FREE_BYTES" 'BEGIN { printf "%.1f", b / 1073741824 }')
if [ "$MEM_BYTES" -gt 0 ]; then
  ok "memory: ${FREE_GIB} GiB free of ${TOTAL_GIB} GiB"
else
  bad "could not read total memory"
  next "sysctl -n hw.memsize"
fi
if [ "$FREE_BYTES" -lt 4294967296 ]; then
  bad "less than 4 GiB free memory (${FREE_GIB} GiB)"
  next "colima stop && colima start --cpu 4 --memory 6 --disk 40 --mount \"${XCODE_APP:-/Applications/Xcode.app}\" --mount \"$REPO_DIR:w\""
fi

FREE_KB=$(df -k "$HOME" 2>/dev/null | awk 'NR == 2 { print $4 }')
FREE_KB=${FREE_KB:-0}
case "$FREE_KB" in
  ''|*[!0-9]*) FREE_KB=0 ;;
esac
FREE_DISK_GIB=$(awk -v k="$FREE_KB" 'BEGIN { printf "%.1f", k / 1048576 }')
if [ "$FREE_KB" -ge 31457280 ]; then
  ok "disk: ${FREE_DISK_GIB} GiB free"
else
  bad "less than 30 GiB free disk (${FREE_DISK_GIB} GiB)"
  next "${ENGINE_BIN:-docker} image rm -f rules-flutter-ios-container:local && ${ENGINE_BIN:-docker} volume rm -f ios-container-bazel-output ios-container-bazel-repo"
fi

if [ "$STATUS" -eq 0 ]; then
  printf 'doctor.sh: all checks passed\n'
else
  printf 'doctor.sh: fix the missing items above, then run doctor.sh again\n'
fi
exit "$STATUS"
