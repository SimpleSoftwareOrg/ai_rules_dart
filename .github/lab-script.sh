#!/usr/bin/env bash
set -euo pipefail

# Generic AOT release compile memory and instruction benchmark for Flutter 3.47.9.
# Runs the same generated Dart app (using dart:ui, all code reachable from main)
# through frontend_server_aot.dart.snapshot and gen_snapshot.

FLUTTER_VERSION="3.47.9"
ENGINE_REV="89c39edfdfae2949f6806e4a315c0c08522238b7"
GCS_BASE="https://storage.googleapis.com/flutter_infra_release/flutter/${ENGINE_REV}"

SIZES="${AOT_SIZES:-2000 5000 6500}"
RUN_TRIES="${AOT_RUN_TRIES:-1}"
RUN_IOS="${AOT_RUN_IOS:-1}"
STEP_TIMEOUT="${AOT_STEP_TIMEOUT:-900}"
MAX_RSS_MIB="${AOT_MAX_RSS_MIB:-5632}"
RUN_KERNEL_ONLY="${AOT_RUN_KERNEL_ONLY:-0}"

# Default GC / heap limit trials (run on the largest size, android-arm64).
# Values are chosen relative to the baseline Linux peak (~2.0 GiB kernel, ~3.4 GiB gen_snapshot at N=6500).
TRY1_KERNEL_FLAGS="${AOT_TRY1_KERNEL_FLAGS:---old_gen_heap_size=1536}"
TRY1_SNAP_FLAGS="${AOT_TRY1_SNAP_FLAGS:---old_gen_heap_size=2400}"
TRY2_KERNEL_FLAGS="${AOT_TRY2_KERNEL_FLAGS:---no-concurrent-mark --no-concurrent-sweep}"
TRY2_SNAP_FLAGS="${AOT_TRY2_SNAP_FLAGS:---no-concurrent-mark --no-concurrent-sweep}"
TRY3_KERNEL_FLAGS="${AOT_TRY3_KERNEL_FLAGS:---marker_tasks=0 --compactor_tasks=0 --scavenger_tasks=0}"
TRY3_SNAP_FLAGS="${AOT_TRY3_SNAP_FLAGS:---marker_tasks=0 --compactor_tasks=0 --scavenger_tasks=0}"

OS_NAME="$(uname -s)"
ARCH_NAME="$(uname -m)"

if [[ -n "${AOT_WORK_DIR:-}" ]]; then
  WORK="$AOT_WORK_DIR"
  mkdir -p "$WORK"
  CLEAN_WORK=0
else
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/flutter-aot-bench.XXXXXX")"
  CLEAN_WORK=1
fi

SDK_DIR="$WORK/sdk"
APPS_DIR="$WORK/apps"
OUT_DIR="$WORK/out"
mkdir -p "$SDK_DIR" "$APPS_DIR" "$OUT_DIR"

cleanup() {
  if [[ "$CLEAN_WORK" -eq 1 ]]; then
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT

echo "=== environment ==="
echo "os=$OS_NAME arch=$ARCH_NAME flutter=$FLUTTER_VERSION engine=$ENGINE_REV"
echo "sizes=$SIZES run_tries=$RUN_TRIES"
if [[ "$OS_NAME" == "Darwin" ]]; then
  uname -a
  sysctl hw.memsize hw.ncpu hw.perflevel0.physicalcpu hw.perflevel1.physicalcpu machdep.cpu.brand_string 2>/dev/null || true
  sw_vers 2>/dev/null || true
  vm_stat 2>/dev/null | head -n 10 || true
else
  uname -a
  echo "nproc=$(nproc)"
  free -m
  echo "perf_event_paranoid=$(cat /proc/sys/kernel/perf_event_paranoid 2>/dev/null || echo unknown)"
fi

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

fetch_and_extract() {
  local rel_path="$1"
  local expected_sha="$2"
  local dest="$3"
  local marker="$dest/.extracted_${expected_sha:0:12}"
  if [[ -f "$marker" ]]; then
    return 0
  fi
  mkdir -p "$dest"
  local zip_file="$WORK/dl_$(echo "$rel_path" | tr '/' '_')"
  echo "fetching $rel_path ..."
  curl -fsSL --retry 3 --retry-delay 2 --max-time 300 -o "$zip_file" "${GCS_BASE}/${rel_path}"
  local actual_sha
  actual_sha="$(sha256_file "$zip_file")"
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    echo "ERROR: sha256 mismatch for $rel_path: expected $expected_sha got $actual_sha" >&2
    exit 1
  fi
  unzip -q -o "$zip_file" -d "$dest"
  rm -f "$zip_file"
  touch "$marker"
}

echo "=== downloading SDK artifacts ==="
fetch_and_extract "flutter_patched_sdk_product.zip" \
  "22a67cf5f4922dce11e747b91f9c504ab6f92aef5df5fa0276c30356a9e64f5a" \
  "$SDK_DIR/patched_sdk_product"

PLATFORM_SDK_DIR="$SDK_DIR/patched_sdk_product/flutter_patched_sdk_product"
if [[ ! -f "$PLATFORM_SDK_DIR/platform_strong.dill" ]]; then
  PLATFORM_SDK_DIR="$(dirname "$(find "$SDK_DIR/patched_sdk_product" -name platform_strong.dill -print -quit)")"
fi

GEN_SNAP_IOS=""
if [[ "$OS_NAME" == "Linux" && "$ARCH_NAME" == "x86_64" ]]; then
  fetch_and_extract "dart-sdk-linux-x64.zip" \
    "06b286505abafc9c484765511648c98565ddc245dfbb63fbb6629f71dc9ddcfa" \
    "$SDK_DIR/dart_sdk"
  fetch_and_extract "linux-x64/artifacts.zip" \
    "2b67cca37fd5b99ed15d2f0b831c7d62478ff77895f40f47ca864b14c6d421f6" \
    "$SDK_DIR/host_tools"
  fetch_and_extract "android-arm64-release/linux-x64.zip" \
    "7cb30a52c62c01f5c302610c73cbeeb550e654c3e67b588a8483e8aa86c742a5" \
    "$SDK_DIR/gen_snap_android"
  DARTAOT="$SDK_DIR/dart_sdk/dart-sdk/bin/dartaotruntime"
  DARTBIN="$SDK_DIR/dart_sdk/dart-sdk/bin/dart"
  FRONTEND="$SDK_DIR/host_tools/frontend_server_aot.dart.snapshot"
  GEN_SNAP_ANDROID="$SDK_DIR/gen_snap_android/gen_snapshot"
elif [[ "$OS_NAME" == "Darwin" && "$ARCH_NAME" == "arm64" ]]; then
  fetch_and_extract "dart-sdk-darwin-arm64.zip" \
    "98838f49523d869039ffa6cc8b69b59684708cc5160bd500c9792dd5d93a10e0" \
    "$SDK_DIR/dart_sdk"
  fetch_and_extract "darwin-arm64/artifacts.zip" \
    "0bbde2505420f902d883100c4e44a83bd918b8314eea4628035a5a4b60e920fd" \
    "$SDK_DIR/host_tools"
  fetch_and_extract "android-arm64-release/darwin-x64.zip" \
    "b3bb81e2e47ab5edea1777ece48c30423dd41451f02c88857af6f058190e9277" \
    "$SDK_DIR/gen_snap_android"
  DARTAOT="$SDK_DIR/dart_sdk/dart-sdk/bin/dartaotruntime"
  DARTBIN="$SDK_DIR/dart_sdk/dart-sdk/bin/dart"
  FRONTEND="$SDK_DIR/host_tools/frontend_server_aot.dart.snapshot"
  GEN_SNAP_ANDROID="$SDK_DIR/gen_snap_android/gen_snapshot"
  if [[ "$RUN_IOS" -eq 1 ]]; then
    fetch_and_extract "ios-release/artifacts.zip" \
      "74ae4aafa7dcef5a96d0a7bddd727fb8c2bf73617d45cb01440c5820952cbf43" \
      "$SDK_DIR/ios_release"
    GEN_SNAP_IOS="$(find "$SDK_DIR/ios_release" -name gen_snapshot_arm64 -type f -print -quit || true)"
    if [[ -n "$GEN_SNAP_IOS" ]]; then
      chmod +x "$GEN_SNAP_IOS"
    fi
  fi
else
  echo "ERROR: unsupported platform $OS_NAME $ARCH_NAME" >&2
  exit 1
fi

chmod +x "$DARTAOT" "$DARTBIN" "$GEN_SNAP_ANDROID"
if [[ ! -f "$FRONTEND" ]]; then
  FRONTEND="$(find "$SDK_DIR/host_tools" -name frontend_server_aot.dart.snapshot -print -quit)"
fi

echo "=== tool binaries ==="
"$DARTBIN" --version 2>&1 || true
file "$DARTAOT" "$GEN_SNAP_ANDROID" || true
if [[ -n "$GEN_SNAP_IOS" ]]; then
  file "$GEN_SNAP_IOS" || true
fi

HAVE_ANDROID_SNAP=1
if [[ "$OS_NAME" == "Darwin" && "$ARCH_NAME" == "arm64" ]]; then
  if ! arch -x86_64 /usr/bin/true >/dev/null 2>&1; then
    echo "Rosetta 2 not ready; attempting install ..."
    if ! softwareupdate --install-rosetta --agree-to-license >/dev/null 2>&1; then
      echo "WARN: Rosetta 2 unavailable; android-arm64 gen_snapshot cannot run"
      HAVE_ANDROID_SNAP=0
    fi
  fi
fi

echo "=== GC flag check ==="
"$DARTAOT" --help --verbose 2>&1 | grep -E "old_gen_heap_size|concurrent_mark|concurrent_sweep|scavenger_tasks|marker_tasks|compactor_tasks" || true
if [[ "$HAVE_ANDROID_SNAP" -eq 1 ]]; then
  "$GEN_SNAP_ANDROID" --help --verbose 2>&1 | grep -E "old_gen_heap_size|concurrent_mark|concurrent_sweep|scavenger_tasks|marker_tasks|compactor_tasks" || true
fi

# Ensure every generated module runs and uses non-deprecated Color API.
cat >"$WORK/bench.py" <<'PYEOF'
import ctypes
import json
import os
import re
import resource
import shutil
import signal
import struct
import subprocess
import sys
import threading
import time

IS_MAC = sys.platform == "darwin"
IS_LINUX = sys.platform.startswith("linux")


def gen_module(idx: int, total: int) -> str:
    tag = f"{idx:05d}"
    imports = [
        "import 'dart:async';",
        "import 'dart:collection';",
        "import 'dart:convert';",
        "import 'dart:math' as math;",
        "import 'dart:typed_data';",
        "import 'dart:ui' as ui;",
    ]
    calls = []
    if idx >= 1:
        p1 = idx - 1
        imports.append(f"import 'm_{p1:05d}.dart' as dep_a;")
        calls.append(f"acc ^= dep_a.step{p1:05d}(seed + {idx});")
    if idx >= 2 and idx % 3 == 0:
        p2 = idx // 2
        imports.append(f"import 'm_{p2:05d}.dart' as dep_b;")
        calls.append(f"acc ^= dep_b.step{p2:05d}(acc ^ {idx});")

    imp_block = "\n".join(imports)
    call_block = "\n  ".join(calls) if calls else "acc ^= seed;"
    k = (idx * 37 + 13) % 97 + 1
    alpha = (idx * 29) % 255 + 1
    r = (idx * 53) % 256
    g = (idx * 71) % 256
    b = (idx * 101) % 256

    return f"""{imp_block}

enum Mode{tag} {{ idle, active, paused, done }}

class Box{tag}<T> {{
  Box{tag}(this.value, this.stamp);
  final T value;
  final int stamp;

  Box{tag}<R> map<R>(R Function(T) fn) => Box{tag}<R>(fn(value), stamp + 1);
}}

class Item{tag} {{
  Item{tag}({{
    required this.id,
    required this.label,
    required this.mode,
    required this.bounds,
    required this.color,
    required this.weights,
  }});

  final int id;
  final String label;
  final Mode{tag} mode;
  final ui.Rect bounds;
  final ui.Color color;
  final List<double> weights;

  Item{tag} copyWith({{int? id, Mode{tag}? mode, ui.Color? color}}) => Item{tag}(
        id: id ?? this.id,
        label: label,
        mode: mode ?? this.mode,
        bounds: bounds,
        color: color ?? this.color,
        weights: weights,
      );

  Map<String, Object?> toJson() => <String, Object?>{{
        'id': id,
        'label': label,
        'mode': mode.index,
        'w': bounds.width,
        'h': bounds.height,
        'c': color.value,
      }};

  int digest(int seed) {{
    var h = seed ^ id ^ label.length ^ color.value ^ mode.index;
    h = (h * 1103515245 + 12345) & 0x7fffffff;
    final area = bounds.width * bounds.height;
    h ^= area.round();
    for (var i = 0; i < weights.length; i++) {{
      h = ((h << 5) - h + (weights[i] * 16).round()) & 0x7fffffff;
    }}
    return h;
  }}
}}

class Service{tag} {{
  Service{tag}(this._offset);
  final int _offset;
  final LinkedHashMap<int, Item{tag}> _cache = LinkedHashMap<int, Item{tag}>();

  ui.Rect _rectFor(int seed) {{
    final dx = ((seed + _offset) % {k + 7}).toDouble() + 1.5;
    final dy = ((seed * 3 + {k}) % 41).toDouble() + 2.5;
    return ui.Rect.fromLTWH(dx, dy, dx + {k}.0, dy + {(k % 19) + 3}.0);
  }}

  Mode{tag} _modeFor(int v) => switch (v & 3) {{
        0 => Mode{tag}.idle,
        1 => Mode{tag}.active,
        2 => Mode{tag}.paused,
        _ => Mode{tag}.done,
      }};

  Item{tag} build(int seed) {{
    final key = seed ^ _offset;
    final existing = _cache[key];
    if (existing != null) return existing;
    final data = Float64List(4);
    for (var i = 0; i < data.length; i++) {{
      data[i] = math.sin((seed + i + {k}) * 0.1) + math.cos((i + {idx % 17}) * 0.2);
    }}
    final item = Item{tag}(
      id: key + {idx},
      label: 'm{tag}_$key',
      mode: _modeFor(seed + {idx}),
      bounds: _rectFor(seed),
      color: ui.Color.fromARGB({alpha}, {r}, {g}, {b}),
      weights: data.toList(growable: false),
    );
    _cache[key] = item;
    return item;
  }}

  int compute(int seed) {{
    final item = build(seed);
    final updated = item.copyWith(id: item.id + 1, mode: _modeFor(seed + 1));
    final encoded = jsonEncode(updated.toJson());
    final boxed = Box{tag}<String>(encoded, seed).map((s) => s.codeUnits.fold<int>(0, (a, b) => a ^ b));
    final offset = ui.Offset(item.bounds.left, item.bounds.top);
    final size = ui.Size(item.bounds.width, item.bounds.height);
    var acc = updated.digest(seed) ^ boxed.value ^ boxed.stamp;
    acc ^= offset.dx.round() ^ size.height.round();
    final completer = Completer<int>.sync()..complete(acc);
    assert(completer.isCompleted);
    return acc;
  }}
}}

int step{tag}(int seed) {{
  final svc = Service{tag}({k});
  return svc.compute(seed) ^ {idx};
}}

int eval{tag}(int seed) {{
  var acc = step{tag}(seed);
  {call_block}
  return acc & 0x7fffffff;
}}
"""


def generate_app(app_dir: str, count: int) -> None:
    if os.path.exists(app_dir):
        shutil.rmtree(app_dir)
    src_dir = os.path.join(app_dir, "lib", "src")
    os.makedirs(src_dir, exist_ok=True)

    total_bytes = 0
    for i in range(count):
        path = os.path.join(src_dir, f"m_{i:05d}.dart")
        text = gen_module(i, count)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        total_bytes += len(text.encode("utf-8"))

    hub_size = 200
    hub_count = (count + hub_size - 1) // hub_size
    for h in range(hub_count):
        start = h * hub_size
        end = min(start + hub_size, count)
        lines = [f"import 'm_{i:05d}.dart';" for i in range(start, end)]
        lines.append("")
        lines.append(f"int runHub{h:03d}(int seed) {{")
        lines.append("  var acc = seed;")
        lines.append("  final fns = <int Function(int)>[")
        for i in range(start, end):
            lines.append(f"    eval{i:05d},")
        lines.append("  ];")
        lines.append("  final idx = seed.abs() % fns.length;")
        lines.append("  acc ^= fns[idx](seed);")
        lines.append("  for (var i = 0; i < fns.length; i++) {")
        lines.append("    acc = (acc ^ fns[i](seed + i)) & 0x7fffffff;")
        lines.append("  }")
        lines.append("  return acc;")
        lines.append("}")
        path = os.path.join(src_dir, f"hub_{h:03d}.dart")
        text = "\n".join(lines) + "\n"
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        total_bytes += len(text.encode("utf-8"))

    main_lines = [f"import 'src/hub_{h:03d}.dart';" for h in range(hub_count)]
    main_lines.append("")
    main_lines.append("void main(List<String> args) {")
    main_lines.append("  final seed = args.length + 1;")
    main_lines.append("  var acc = seed;")
    for h in range(hub_count):
        main_lines.append(f"  acc = (acc ^ runHub{h:03d}(seed + {h})) & 0x7fffffff;")
    main_lines.append("  print(acc);")
    main_lines.append("}")
    main_path = os.path.join(app_dir, "lib", "main.dart")
    main_text = "\n".join(main_lines) + "\n"
    with open(main_path, "w", encoding="utf-8") as f:
        f.write(main_text)
    total_bytes += len(main_text.encode("utf-8"))

    pkg_cfg = {
        "configVersion": 2,
        "packages": [
            {
                "name": "sample_app",
                "rootUri": ".",
                "packageUri": "lib/",
                "languageVersion": "3.5",
            }
        ],
    }
    with open(os.path.join(app_dir, "package_config.json"), "w", encoding="utf-8") as f:
        json.dump(pkg_cfg, f, indent=2)

    dart_files = count + hub_count + 1
    import hashlib
    h = hashlib.sha256(main_text.encode("utf-8")).hexdigest()[:16]
    print(f"APP modules={count} dart_files={dart_files} source_bytes={total_bytes} main_sha16={h}", flush=True)


class LinuxInsnCounter:
    def __init__(self):
        mach = os.uname().machine
        nr = {"x86_64": 298, "aarch64": 241}[mach]
        self.libc = ctypes.CDLL(None, use_errno=True)
        # PERF_TYPE_HARDWARE=0, size=128, PERF_COUNT_HW_INSTRUCTIONS=1,
        # read_format = TOTAL_TIME_ENABLED | TOTAL_TIME_RUNNING (1 | 2),
        # flags = inherit | exclude_kernel | exclude_hv
        flags = (1 << 1) | (1 << 5) | (1 << 6)
        attr = struct.pack("IIQQQQQ", 0, 128, 1, 0, 0, 1 | 2, flags).ljust(128, b"\0")
        self.fd = self.libc.syscall(nr, attr, 0, -1, -1, 8)
        if self.fd < 0:
            e = ctypes.get_errno()
            raise OSError(e, os.strerror(e))

    def read(self):
        value, enabled, running = struct.unpack("QQQ", os.read(self.fd, 24))
        os.close(self.fd)
        mux = False
        if enabled and running > 0 and running < enabled:
            value = int(value * (enabled / running))
            mux = True
        return value, mux


def _linux_proc_rss_kib(pid: int) -> int:
    try:
        with open(f"/proc/{pid}/status", "r", encoding="utf-8") as f:
            for line in f:
                if line.startswith("VmRSS:"):
                    return int(line.split()[1])
    except OSError:
        return 0
    return 0


def _mac_tree_rss_kib(root_pid: int) -> int:
    try:
        out = subprocess.check_output(
            ["ps", "-axo", "pid=,ppid=,rss="],
            text=True,
            timeout=2,
        )
    except Exception:
        return 0
    children = {}
    rss_map = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) != 3:
            continue
        try:
            p, pp, r = int(parts[0]), int(parts[1]), int(parts[2])
        except ValueError:
            continue
        children.setdefault(pp, []).append(p)
        rss_map[p] = r
    total = 0
    stack = [root_pid]
    seen = set()
    while stack:
        cur = stack.pop()
        if cur in seen:
            continue
        seen.add(cur)
        total += rss_map.get(cur, 0)
        stack.extend(children.get(cur, ()))
    return total


def _watch_and_wait(proc: subprocess.Popen, max_rss_mib: int, timeout_s: int, is_mac: bool):
    limit_kib = max_rss_mib * 1024
    peak_kib = 0
    killed_reason = None
    start = time.monotonic()
    poll_s = 0.1 if is_mac else 0.05
    while True:
        rc = proc.poll()
        if rc is not None:
            return rc, peak_kib, killed_reason
        rss_kib = _mac_tree_rss_kib(proc.pid) if is_mac else _linux_proc_rss_kib(proc.pid)
        if rss_kib > peak_kib:
            peak_kib = rss_kib
        if limit_kib > 0 and rss_kib > limit_kib:
            killed_reason = f"rss_guard_exceeded rss_mib={rss_kib/1024:.1f} limit_mib={max_rss_mib}"
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                try:
                    proc.kill()
                except OSError:
                    pass
            proc.wait()
            return 137, peak_kib, killed_reason
        if time.monotonic() - start > timeout_s:
            killed_reason = f"timeout_exceeded timeout_s={timeout_s}"
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                try:
                    proc.kill()
                except OSError:
                    pass
            proc.wait()
            return 124, peak_kib, killed_reason
        time.sleep(poll_s)


def run_measured(label: str, timeout_s: int, max_rss_mib: int, log_path: str, cmd: list[str]) -> None:
    if IS_MAC:
        full_cmd = ["/usr/bin/time", "-l", *cmd]
        with open(log_path, "wb") as lf, open(log_path + ".time", "wb") as tf:
            proc = subprocess.Popen(
                full_cmd,
                stdout=lf,
                stderr=tf,
                start_new_session=True,
            )
            rc, peak_kib, killed_reason = _watch_and_wait(proc, max_rss_mib, timeout_s, is_mac=True)
        with open(log_path + ".time", "r", encoding="utf-8", errors="replace") as tf:
            err_text = tf.read()
        if killed_reason is not None:
            print(
                f"GUARD_KILLED label={label} os=darwin-arm64 {killed_reason} "
                f"peak_poll_mib={peak_kib/1024:.1f}",
                flush=True,
            )
            sys.exit(rc)
        if rc != 0:
            print(f"RESULT label={label} rc={rc} ERROR", flush=True)
            print(err_text[-2000:], file=sys.stderr)
            with open(log_path, "rb") as lf:
                tail = lf.read()[-2000:].decode("utf-8", errors="replace")
                print(tail, file=sys.stderr)
            sys.exit(rc)

        def grab(pattern):
            m = re.search(pattern, err_text)
            return int(m.group(1)) if m else -1

        max_rss = grab(r"(\d+)\s+maximum resident set size")
        footprint = grab(r"(\d+)\s+peak memory footprint")
        insns = grab(r"(\d+)\s+instructions retired")
        cycles = grab(r"(\d+)\s+cycles elapsed")
        rss_mib = max_rss / (1024 * 1024) if max_rss >= 0 else -1
        fp_mib = footprint / (1024 * 1024) if footprint >= 0 else -1
        print(
            f"RESULT label={label} rc=0 os=darwin-arm64 "
            f"rss_bytes={max_rss} rss_mib={rss_mib:.1f} "
            f"footprint_bytes={footprint} footprint_mib={fp_mib:.1f} "
            f"poll_mib={peak_kib/1024:.1f} "
            f"insns={insns} cycles={cycles} mux=0",
            flush=True,
        )
    elif IS_LINUX:
        # Use a dedicated child process via os.fork so perf_event(pid=0, inherit=1)
        # counts only the measured command (and its threads/children), not our Python harness.
        r_fd, w_fd = os.pipe()
        pid = os.fork()
        if pid == 0:
            os.close(r_fd)
            try:
                counter = LinuxInsnCounter()
                with open(log_path, "wb") as lf:
                    sub = subprocess.Popen(
                        cmd,
                        stdout=lf,
                        stderr=subprocess.STDOUT,
                        start_new_session=True,
                    )
                    rc, peak_kib, killed_reason = _watch_and_wait(sub, max_rss_mib, timeout_s, is_mac=False)
                insns, mux = counter.read()
                kr = killed_reason or "OK"
                payload = f"{rc} {insns} {1 if mux else 0} {peak_kib} {kr}\n".encode()
                os.write(w_fd, payload)
                os.close(w_fd)
                os._exit(rc)
            except Exception as exc:
                os.write(w_fd, f"ERR {exc}\n".encode())
                os.close(w_fd)
                os._exit(2)
        os.close(w_fd)
        _, status, ru = os.wait4(pid, 0)
        msg = os.read(r_fd, 4096).decode("utf-8", errors="replace").strip()
        os.close(r_fd)
        if not msg or msg.startswith("ERR"):
            print(f"RESULT label={label} rc=2 ERROR msg={msg}", flush=True)
            sys.exit(2)
        parts = msg.split(None, 4)
        rc = int(parts[0])
        insns = int(parts[1])
        mux = int(parts[2])
        peak_kib = int(parts[3])
        kr = parts[4] if len(parts) > 4 else "OK"
        if kr != "OK":
            print(
                f"GUARD_KILLED label={label} os=linux-x64 {kr} "
                f"peak_poll_mib={peak_kib/1024:.1f} ru_maxrss_mib={ru.ru_maxrss/1024:.1f} insns={insns}",
                flush=True,
            )
            sys.exit(rc)
        if rc != 0:
            print(f"RESULT label={label} rc={rc} ERROR", flush=True)
            with open(log_path, "rb") as lf:
                print(lf.read()[-2000:].decode("utf-8", errors="replace"), file=sys.stderr)
            sys.exit(rc)
        rss_bytes = ru.ru_maxrss * 1024
        rss_mib = rss_bytes / (1024 * 1024)
        print(
            f"RESULT label={label} rc=0 os=linux-x64 "
            f"rss_bytes={rss_bytes} rss_mib={rss_mib:.1f} "
            f"footprint_bytes=-1 footprint_mib=-1 "
            f"poll_mib={peak_kib/1024:.1f} "
            f"insns={insns} cycles=-1 mux={mux}",
            flush=True,
        )
    else:
        raise RuntimeError(f"unsupported platform: {sys.platform}")


def main():
    mode = sys.argv[1]
    if mode == "gen":
        generate_app(sys.argv[2], int(sys.argv[3]))
    elif mode == "run":
        run_measured(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5], sys.argv[6:])
    else:
        raise SystemExit(f"unknown mode: {mode}")


if __name__ == "__main__":
    main()
PYEOF

run_kernel() {
  local label="$1"
  local app_dir="$2"
  local target_os="$3"
  local out_dill="$4"
  shift 4
  local vm_flags=("$@")
  local cmd=("$DARTAOT")
  if [[ $# -gt 0 ]]; then
    cmd+=("${vm_flags[@]}")
  fi
  cmd+=(
    "$FRONTEND"
    "--sdk-root" "${PLATFORM_SDK_DIR}/"
    "--target" "flutter"
    "--packages" "${app_dir}/package_config.json"
    "--output-dill" "$out_dill"
    "--verbosity=error"
    "--aot"
    "--tfa"
    "--no-embed-source-text"
    "-Ddart.vm.product=true"
    "--filesystem-root" "$app_dir"
    "--filesystem-scheme" "org-dartlang-app"
    "--target-os" "$target_os"
    "--delete-tostring-package-uri=dart:ui"
    "--delete-tostring-package-uri=package:flutter"
    "package:sample_app/main.dart"
  )
  python3 "$WORK/bench.py" run "$label" "$STEP_TIMEOUT" "$MAX_RSS_MIB" "$OUT_DIR/${label}.log" "${cmd[@]}" || return $?
  local sz sha
  sz="$(wc -c < "$out_dill" | tr -d ' ')"
  sha="$(sha256_file "$out_dill")"
  echo "ARTIFACT label=$label bytes=$sz sha256=$sha"
}

run_snap_android() {
  local label="$1"
  local in_dill="$2"
  local out_so="$3"
  shift 3
  local vm_flags=("$@")
  local cmd=("$GEN_SNAP_ANDROID")
  if [[ $# -gt 0 ]]; then
    cmd+=("${vm_flags[@]}")
  fi
  cmd+=(
    "--deterministic"
    "--snapshot_kind=app-aot-elf"
    "--elf=${out_so}"
    "--strip"
    "$in_dill"
  )
  python3 "$WORK/bench.py" run "$label" "$STEP_TIMEOUT" "$MAX_RSS_MIB" "$OUT_DIR/${label}.log" "${cmd[@]}" || return $?
  local sz sha
  sz="$(wc -c < "$out_so" | tr -d ' ')"
  sha="$(sha256_file "$out_so")"
  echo "ARTIFACT label=$label bytes=$sz sha256=$sha"
}

run_snap_ios() {
  local label="$1"
  local in_dill="$2"
  local out_dylib="$3"
  shift 3
  local vm_flags=("$@")
  local cmd=("$GEN_SNAP_IOS")
  if [[ $# -gt 0 ]]; then
    cmd+=("${vm_flags[@]}")
  fi
  cmd+=(
    "--deterministic"
    "--snapshot_kind=app-aot-macho-dylib"
    "--macho=${out_dylib}"
    "--strip"
    "--macho-install-name=@rpath/App.framework/App"
    "--macho-rpath=@executable_path/Frameworks,@loader_path/Frameworks"
    "$in_dill"
  )
  python3 "$WORK/bench.py" run "$label" "$STEP_TIMEOUT" "$MAX_RSS_MIB" "$OUT_DIR/${label}.log" "${cmd[@]}" || return $?
  local sz sha
  sz="$(wc -c < "$out_dylib" | tr -d ' ')"
  sha="$(sha256_file "$out_dylib")"
  echo "ARTIFACT label=$label bytes=$sz sha256=$sha"
}

echo "=== baseline runs ==="
LARGEST=""
BASE_KERNEL_SHA=""
BASE_SNAP_SHA=""
BASE_DILL_PATH=""
LAST_APP_DIR=""

for N in $SIZES; do
  LARGEST="$N"
  app_dir="$APPS_DIR/app_$N"
  python3 "$WORK/bench.py" gen "$app_dir" "$N"

  dill_android="$OUT_DIR/app_${N}_android.dill"
  so_android="$OUT_DIR/app_${N}_android.so"
  run_kernel "s${N}_kernel_android" "$app_dir" "android" "$dill_android"
  BASE_KERNEL_SHA="$(sha256_file "$dill_android")"

  if [[ "$HAVE_ANDROID_SNAP" -eq 1 && "$RUN_KERNEL_ONLY" -eq 0 ]]; then
    run_snap_android "s${N}_snap_android" "$dill_android" "$so_android"
    BASE_SNAP_SHA="$(sha256_file "$so_android")"
    rm -f "$so_android"
  fi

  if [[ "$OS_NAME" == "Darwin" && -n "$GEN_SNAP_IOS" ]]; then
    dill_ios="$OUT_DIR/app_${N}_ios.dill"
    dylib_ios="$OUT_DIR/app_${N}_ios.dylib"
    run_kernel "s${N}_kernel_ios" "$app_dir" "ios" "$dill_ios"
    run_snap_ios "s${N}_snap_ios" "$dill_ios" "$dylib_ios"
    rm -f "$dill_ios" "$dylib_ios"
  fi

  if [[ -n "$BASE_DILL_PATH" && "$BASE_DILL_PATH" != "$dill_android" ]]; then
    rm -f "$BASE_DILL_PATH"
  fi
  if [[ -n "$LAST_APP_DIR" && "$LAST_APP_DIR" != "$app_dir" ]]; then
    rm -rf "$LAST_APP_DIR"
  fi
  BASE_DILL_PATH="$dill_android"
  LAST_APP_DIR="$app_dir"
done

if [[ "$RUN_TRIES" -eq 1 && -n "$LARGEST" ]]; then
  echo "=== GC and heap limit tries on s${LARGEST} (android-arm64) ==="
  run_try() {
    local name="$1"
    local k_flags_str="$2"
    local s_flags_str="$3"
    local -a k_flags=()
    local -a s_flags=()
    if [[ -n "$k_flags_str" ]]; then
      read -r -a k_flags <<< "$k_flags_str"
    fi
    if [[ -n "$s_flags_str" ]]; then
      read -r -a s_flags <<< "$s_flags_str"
    fi
    echo "--- try=$name k_flags=[$k_flags_str] s_flags=[$s_flags_str] ---"
    local tdill="$OUT_DIR/try_${name}.dill"
    local tso="$OUT_DIR/try_${name}.so"
    if run_kernel "try_${name}_kernel" "$LAST_APP_DIR" "android" "$tdill" ${k_flags[@]+"${k_flags[@]}"}; then
      local ksha
      ksha="$(sha256_file "$tdill")"
      echo "VERIFY label=try_${name}_kernel matches_baseline=$([[ "$ksha" == "$BASE_KERNEL_SHA" ]] && echo YES || echo NO)"
      rm -f "$tdill"
    else
      echo "TRY_FAILED label=try_${name}_kernel"
      rm -f "$tdill"
    fi
    if [[ "$HAVE_ANDROID_SNAP" -eq 1 ]]; then
      if run_snap_android "try_${name}_snap" "$BASE_DILL_PATH" "$tso" ${s_flags[@]+"${s_flags[@]}"}; then
        local ssha
        ssha="$(sha256_file "$tso")"
        echo "VERIFY label=try_${name}_snap matches_baseline=$([[ "$ssha" == "$BASE_SNAP_SHA" ]] && echo YES || echo NO)"
        rm -f "$tso"
      else
        echo "TRY_FAILED label=try_${name}_snap"
        rm -f "$tso"
      fi
    fi
  }

  run_try "heap" "$TRY1_KERNEL_FLAGS" "$TRY1_SNAP_FLAGS"
  run_try "noconc" "$TRY2_KERNEL_FLAGS" "$TRY2_SNAP_FLAGS"
  run_try "threads0" "$TRY3_KERNEL_FLAGS" "$TRY3_SNAP_FLAGS"
fi

echo "=== done ==="
