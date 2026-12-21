/// Watches the workspace for Dart source changes.
library;

import 'dart:async';
import 'dart:io';

/// Whether [path] is a Dart source file worth rebuilding for.
bool isDartSourcePath(String path) {
  final String normalized = path.replaceAll(r'\', '/');
  if (!normalized.endsWith('.dart')) return false;
  for (final String part in normalized.split('/')) {
    if (part == '.dart_tool' ||
        part == '.git' ||
        part == 'bazel-out' ||
        part.startsWith('bazel-')) {
      return false;
    }
  }
  return true;
}

/// Emits an event after Dart files under [workspace] change and settle.
class SourceWatcher {
  /// Watches [workspace] recursively, debouncing changes by [debounce].
  SourceWatcher(
    this.workspace, {
    this.debounce = const Duration(milliseconds: 200),
  });

  /// The workspace root being watched.
  final String workspace;

  /// How long changes must be quiet before an event is emitted.
  final Duration debounce;

  final StreamController<void> _changes = StreamController<void>();
  StreamSubscription<FileSystemEvent>? _subscription;
  Timer? _timer;

  /// Changes emitted after the debounce interval.
  Stream<void> get changes => _changes.stream;

  /// Starts watching [workspace].
  void start() {
    _subscription = Directory(workspace)
        .watch(recursive: true)
        .listen(_onEvent, onError: _onError);
  }

  void _onEvent(FileSystemEvent event) {
    final String normalizedRoot = workspace.replaceAll(r'\', '/');
    final root = normalizedRoot.endsWith('/')
        ? normalizedRoot
        : '$normalizedRoot/';
    final String path = event.path.replaceAll(r'\', '/');
    final String relative = path.startsWith(root)
        ? path.substring(root.length)
        : path;
    if (!isDartSourcePath(relative)) return;
    _timer?.cancel();
    _timer = Timer(debounce, () {
      if (!_changes.isClosed) _changes.add(null);
    });
  }

  void _onError(Object error, StackTrace stackTrace) {
    if (!_changes.isClosed) _changes.addError(error, stackTrace);
  }

  /// Stops watching and closes [changes].
  Future<void> dispose() async {
    _timer?.cancel();
    _timer = null;
    await _subscription?.cancel();
    _subscription = null;
    await _changes.close();
  }
}
