/// A file copy that reads through links on every system.
library;

import 'dart:io';

/// Copies the file at [from] to [to], reading through a link at [from].
///
/// On Windows `File.copySync` refuses a link and says that it cannot find the
/// file. With `startup --windows_enable_symlinks` the output of a Bazel symlink
/// action is one.
void copyFollowingLinks(String from, String to) {
  final source = File(from);
  if (Platform.isWindows && FileSystemEntity.isLinkSync(from)) {
    File(source.resolveSymbolicLinksSync()).copySync(to);
  } else {
    source.copySync(to);
  }
}
