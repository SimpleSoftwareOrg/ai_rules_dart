/// Counter: one `inherit=1` counter on `pid=0`, optional role extras.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'host.dart';
import 'insn_summary.dart';

export 'insn_summary.dart';

/// Linux `perf_event_open` syscall number (`x86_64`=298, `aarch64`=241).
int? perfEventSyscallNr([Abi? abi]) => switch (abi ?? Abi.current()) {
  Abi.linuxX64 => 298,
  Abi.linuxArm64 => 241,
  _ => null,
};

/// Packs 128-byte `perf_event_attr` (`HARDWARE`, `INSTRUCTIONS`, `inherit`).
Uint8List packPerfEventAttr({bool onExec = false}) {
  final b = Uint8List(128);
  ByteData.sublistView(b)
    ..setUint32(4, 128, Endian.little)
    ..setUint64(8, 1, Endian.little)
    ..setUint64(32, 3, Endian.little)
    ..setUint64(40, 98 | (onExec ? 4097 : 0), Endian.little);
  return b;
}

List<int> _tidsOf(int pid, String procRoot) {
  final td = Directory('$procRoot/$pid/task');
  if (!td.existsSync()) return [pid];
  return [
    for (final e in td.listSync(followLinks: false))
      if (int.tryParse(e.uri.pathSegments.lastWhere((s) => s.isNotEmpty))
          case final int t)
        t,
  ]..sort();
}

final _d = DynamicLibrary.process();
final _sc = _d
    .lookupFunction<
      Int64 Function(Int64, Pointer<Uint8>, Int32, Int32, Int32, Uint64),
      int Function(int, Pointer<Uint8>, int, int, int, int)
    >('syscall');
final _rd = _d
    .lookupFunction<
      IntPtr Function(Int32, Pointer<Uint8>, IntPtr),
      int Function(int, Pointer<Uint8>, int)
    >('read');
final _cl = _d.lookupFunction<Int32 Function(Int32), int Function(int)>(
  'close',
);
final _ca = _d
    .lookupFunction<
      Pointer<Uint8> Function(IntPtr, IntPtr),
      Pointer<Uint8> Function(int, int)
    >('calloc');
final _fr = _d
    .lookupFunction<
      Void Function(Pointer<Uint8>),
      void Function(Pointer<Uint8>)
    >('free');
final _er = _d
    .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
      '__errno_location',
    );

/// Opens a real Linux `perf_event_open` counter for [pid] via `dart:ffi`.
PerfHandle openLinuxPerf(
  int pid, {
  bool onExec = false,
  String procRoot = '/proc',
}) {
  final nr = Platform.isLinux ? perfEventSyscallNr() : null;
  if (nr == null) throw InsnUnavailable(formatNotCountedReason());
  final a = _ca(128, 1);
  try {
    a.asTypedList(128).setAll(0, packPerfEventAttr(onExec: onExec));
    final fd = _sc(nr, a, pid, -1, -1, 8);
    if (fd < 0) {
      throw InsnUnavailable(
        formatNotCountedReason(
          errno: _er().value,
          paranoid: readPerfEventParanoid(procRoot),
        ),
      );
    }
    var open = true;
    return (
      read: () {
        if (!open) throw const InsnUnavailable('counter closed');
        final b = _ca(24, 1);
        try {
          final n = _rd(fd, b, 24);
          if (n < 24) {
            throw InsnUnavailable(
              n < 0 ? 'read errno ${_er().value}' : 'short read $n/24',
            );
          }
          return parsePerfReadFormat(Uint8List.fromList(b.asTypedList(24)));
        } finally {
          _fr(b);
        }
      },
      close: () {
        if (open) {
          _cl(fd);
          open = false;
        }
      },
    );
  } finally {
    _fr(a);
  }
}

/// One `inherit=1` counter opened on `pid=0` before the first child starts.
final class RootInsnCounter {
  RootInsnCounter._(this._h, this.reason);
  final PerfHandle? _h;

  /// Why counting is unavailable, or null when [active].
  final String? reason;

  /// Tries `perf_event_open(0)` directly (never skips on `perf_event_paranoid`).
  factory RootInsnCounter.open({PerfOpener? opener, String? os}) {
    final p = os ?? Platform.operatingSystem;
    if (p != 'linux' || (opener == null && perfEventSyscallNr() == null)) {
      return RootInsnCounter._(null, formatNotCountedReason(os: p));
    }
    try {
      return RootInsnCounter._((opener ?? openLinuxPerf)(0), null);
    } on InsnUnavailable catch (e) {
      return RootInsnCounter._(null, e.reason);
    }
  }

  /// Whether the root counter is active.
  bool get active => _h != null;

  /// Reads the cumulative instruction count, or `"not counted"`.
  InsnSummary read() {
    if (_h == null) return InsnSummary.notCounted(reason ?? 'not available');
    try {
      final s = _h.read();
      return s.enabled > 0 && s.running < s.enabled
          ? InsnSummary.notCounted(
              'counter shared: ${s.running}/${s.enabled} ns',
            )
          : InsnSummary.counted(total: s.value);
    } on InsnUnavailable catch (e) {
      return InsnSummary.notCounted(e.reason);
    }
  }

  /// Closes the underlying descriptor.
  void close() => _h?.close();
}

/// Optional best-effort role counters for a live server tree (never alters total).
final class RoleInsnSampler {
  /// Creates a role sampler using [opener] (defaults to [openLinuxPerf]).
  RoleInsnSampler({PerfOpener? opener}) : _open = opener ?? openLinuxPerf;
  final PerfOpener _open;
  final _hs = <({String role, PerfHandle h})>[];
  final _unread = <String, String>{};

  void _closeAll([String? unreadReason]) {
    for (final h in _hs) {
      if (unreadReason != null) {
        _unread.putIfAbsent(h.role, () => unreadReason);
      }
      h.h.close();
    }
    _hs.clear();
  }

  /// Attaches best-effort counters; stops and closes all fds on errno 24/23.
  void attachTree(int? root, Host host) {
    if (root == null) return;
    String? fdErr;
    for (final pid in host.tree(root)) {
      final role = classifyProcess(
        host.cmdline(pid),
        stderrPath: host.stderrPath(pid),
      );
      if (fdErr != null) {
        _unread.putIfAbsent(role, () => fdErr!);
        continue;
      }
      final List<int> tids;
      try {
        tids = _tidsOf(pid, host.procRoot);
      } on PathNotFoundException {
        continue;
      } on FileSystemException catch (e) {
        _unread.putIfAbsent(role, () => 'task errno ${e.osError?.errorCode}');
        continue;
      }
      for (final tid in tids) {
        try {
          _hs.add((role: role, h: _open(tid)));
        } on InsnUnavailable catch (e) {
          if (e.reason.contains('ESRCH')) continue;
          _unread.putIfAbsent(role, () => e.reason);
          if (e.reason.contains('errno 24') || e.reason.contains('errno 23')) {
            fdErr = e.reason;
            _closeAll(fdErr);
            break;
          }
        }
      }
    }
  }

  /// Reads and closes all role handles, dropping any partially unreadable role.
  ({Map<String, int> byRole, Map<String, String> unreadRoles}) stop() {
    final byRole = <String, int>{};
    try {
      for (final e in _hs) {
        try {
          final s = e.h.read();
          if (s.enabled > 0 && s.running < s.enabled) {
            _unread.putIfAbsent(e.role, () => 'counter shared');
          } else {
            byRole[e.role] = (byRole[e.role] ?? 0) + s.value;
          }
        } on InsnUnavailable catch (err) {
          _unread.putIfAbsent(e.role, () => err.reason);
        }
      }
      for (final bad in _unread.keys) {
        byRole.remove(bad);
      }
      return (
        byRole: sortInsnRoles(byRole),
        unreadRoles: Map.unmodifiable(_unread),
      );
    } finally {
      _closeAll();
    }
  }
}
