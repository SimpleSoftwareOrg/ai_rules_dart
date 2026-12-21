/// Decodes interactive hot-reload keys.
library;

/// A command typed at the dev tool's terminal.
enum DevKey {
  /// Rebuild and hot reload (`r`).
  reload,

  /// Rebuild and restart the program (`R`).
  restart,

  /// Stop the program and quit (`q`).
  quit,
}

/// Decodes [text] into keys, ignoring everything except `r`, `R` and `q`.
List<DevKey> decodeKeys(String text) => <DevKey>[
  for (final int unit in text.codeUnits)
    if (unit == 0x72)
      DevKey.reload
    else if (unit == 0x52)
      DevKey.restart
    else if (unit == 0x71)
      DevKey.quit,
];
