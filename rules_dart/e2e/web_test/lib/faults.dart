/// Throws [StateError] after [depth] calls of itself.
int deepFault(int depth) =>
    depth == 0 ? throw StateError('deep fault — ü') : deepFault(depth - 1);
