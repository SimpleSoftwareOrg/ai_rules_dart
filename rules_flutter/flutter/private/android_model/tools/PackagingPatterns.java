// AGP's packaging glob rules (excludes, pickFirsts, merges, jniLibs.keepDebugSymbols).
// Kept apart from Apk.java, which needs AGP's signer, so tests run on any host.
package rules_flutter.android;

import java.nio.file.FileSystems;
import java.nio.file.Path;
import java.nio.file.PathMatcher;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;

class PackagingPatterns {
  final List<PathMatcher> matchers = new ArrayList<>();

  PackagingPatterns(List<String> globs) {
    for (String g : globs) {
      matchers.add(FileSystems.getDefault().getPathMatcher("glob:" + normalized(g)));
    }
  }

  /**
   * The pattern as it is matched against `/<path>`. AGP takes a packaging pattern with or without
   * the leading slash (`pickFirsts += "lib/x86/libc++_shared.so"` and `"/lib/x86/libc++_shared.so"`
   * are the same); `**` at the start already spans it.
   */
  static String normalized(String glob) {
    return glob.startsWith("/") || glob.startsWith("**") ? glob : "/" + glob;
  }

  boolean matches(String name) {
    if (matchers.isEmpty()) return false;
    Path p = Paths.get(name.startsWith("/") ? name : "/" + name);
    for (PathMatcher m : matchers) {
      if (m.matches(p)) return true;
    }
    return false;
  }
}
