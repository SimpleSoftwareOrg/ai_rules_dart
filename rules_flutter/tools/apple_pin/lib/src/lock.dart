/// One pin of an app at a time: the lock a pin holds from its first change to its end.
library;

import 'dart:io';

import 'package:apple_pin/src/app.dart';
import 'package:path/path.dart' as p;

/// What the error number of a refused file lock says on [system] (`Platform.operatingSystem`); the
/// same number is another error on another system.
LockRefusal lockRefusal(int? error, String system) => switch ((system, error)) {
  // EAGAIN and EACCES; on Windows ERROR_LOCK_VIOLATION.
  ('linux', 11 || 13) ||
  ('macos', 35 || 13) ||
  ('windows', 33) => LockRefusal.held,
  // ENOLCK, ENOTSUP and EOPNOTSUPP; on Windows ERROR_NOT_SUPPORTED.
  ('linux', 37 || 95) ||
  ('macos', 77 || 45 || 102) ||
  ('windows', 50) => LockRefusal.unsupported,
  _ => LockRefusal.other,
};

/// Why the system did not lock a file.
enum LockRefusal {
  /// Another process has the lock.
  held,

  /// The file system has no locks, as some network folders.
  unsupported,

  /// Something else.
  other,
}

/// Locks [app] for this pin: two at once would change the plugin list and `ios/Podfile.lock` under
/// each other. The system frees the lock when the process ends, however it ends; the file stays.
/// Null where the file system has no locks.
RandomAccessFile? holdApp(App app) {
  final file = File(p.join(app.dir, '.dart_tool', 'apple_pin.lock'));
  RandomAccessFile? held;
  try {
    file.parent.createSync(recursive: true);
    held = file.openSync(mode: FileMode.append);
    try {
      held.lockSync();
    } on FileSystemException catch (e) {
      switch (lockRefusal(e.osError?.errorCode, Platform.operatingSystem)) {
        case LockRefusal.held:
          throw PinException(_heldBy(app, file));
        case LockRefusal.unsupported:
          held.closeSync();
          stderr.writeln(
            'apple_pin: ${file.path}: this file system has no locks, so nothing keeps a second pin of '
            'the app away; run one at a time',
          );
          return null;
        case LockRefusal.other:
          rethrow;
      }
    }
    return held
      ..truncateSync(0)
      ..setPositionSync(0)
      ..writeStringSync('$pid\n')
      ..flushSync();
  } on FileSystemException catch (e) {
    held?.closeSync();
    throw PinException(
      'cannot lock the app with ${file.path}: ${e.osError?.message ?? e.message}. A pin needs to write '
      'that file; this one changed nothing',
    );
  } on PinException {
    held?.closeSync();
    rethrow;
  }
}

String _heldBy(App app, File file) {
  var holder = '';
  try {
    holder = file.readAsStringSync().trim();
  } on FileSystemException {
    // Windows does not let another process read a locked file.
  }
  return 'another pin of ${app.dir} is running${holder.isEmpty ? '' : ' (process $holder)'}. This one '
      'changed nothing; pin again when that one has ended';
}
