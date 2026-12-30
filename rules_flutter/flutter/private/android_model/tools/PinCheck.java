// The stale-pin check: the pin file records the sha256 of the files it was computed from (the app's
// Gradle files, and the google-services.json files Gradle looks for, `absent` where there is none)
// and, of the pub lock, what the Android side depends on: the plugins that have an Android side, with
// their versions. A build whose files or plugins differ fails here, with the
// command that pins again. The lock's other packages can change without a new pin. A plugin the pin
// has and the lock holds at the same version, but whose Bazel target declares no Android side (an
// overlay that leaves it out), fails with what fixes it: pinning again cannot. So does the reverse: a
// plugin whose Bazel target declares an Android side that Gradle did not see, the lock holding the
// package at the same version when the pin was written (`lock_packages`).
package rules_flutter.android;

import java.io.PrintStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;

final class PinCheck {
  /**
   * `pincheck --out stamp --pin "<command>" --model <label> --input <path>=<sha256>=<file or empty> ...
   * [--optional-input <path>=<sha256 or absent>=<file or empty> ...] [--input-dir <dir>=<sha256 of
   * its sorted file list> --jar-dir <dir>=<sha256 of the sorted list of its .jar and .aar files>
   * --input-dir-file <path of a file there now> ...] [--plugin-list <file> --plugin "<name> <version>" ...]`: `--plugin-list` is the build's own list
   * (`complete` or `partial`, then the plugins that have an Android side, a line each, `=<name>
   * <version>` for each package of the lock the list covers, and `~<name>` for each it does not),
   * `--plugin` the pin's. `--pin-records-packages` says the pin records every package of the lock it
   * was written for (`lock_packages`), each given as `--pin-package "<name> <version>"`; a pin written
   * before it did records none.
   */
  static int run(List<String> args, PrintStream err) throws Exception {
    // `--input` and `--optional-input` are `<path>=<sha256>=<file or empty>`; an optional input (a
    // file Gradle reads only when it exists) may have `absent` for its sha256.
    ToolArgs a = new ToolArgs(args, List.of("--pin-records-packages"));
    List<String> changed = new ArrayList<>();
    for (String spec : a.all("--input")) changed(spec, changed);
    for (String spec : a.all("--optional-input")) changed(spec, changed);
    List<String> inPaths = a.all("--input-path");
    List<String> inShas = a.all("--input-sha");
    List<String> inFiles = a.all("--input-file");
    if (inPaths.size() != inShas.size() || inPaths.size() != inFiles.size()) {
      throw new IllegalArgumentException("--input-path, --input-sha and --input-file must occur the same number of times");
    }
    for (int i = 0; i < inPaths.size(); i++) {
      changed(inPaths.get(i), inShas.get(i), inFiles.get(i), changed);
    }
    // A directory of build logic, or one a `fileTree` takes libraries from (`--jar-dir`): the sha256 of
    // the sorted paths of its files, one a line. One directory can lie in another.
    List<String> dirs = new ArrayList<>(a.all("--input-dir"));
    int jarDirs = dirs.size();
    dirs.addAll(a.all("--jar-dir"));
    for (int i = 0; i < dirs.size(); i++) {
      String spec = dirs.get(i);
      String dir = spec.substring(0, spec.lastIndexOf('='));
      java.util.SortedSet<String> files = new java.util.TreeSet<>();
      for (String f : a.all("--input-dir-file")) {
        if (f.startsWith(dir + "/") && listed(f.substring(dir.length() + 1), i >= jarDirs)) files.add(f.substring(dir.length() + 1));
      }
      MessageDigest md = MessageDigest.getInstance("SHA-256");
      for (String f : files) md.update((f + "\n").getBytes(java.nio.charset.StandardCharsets.UTF_8));
      if (!HexFormat.of().formatHex(md.digest()).equals(spec.substring(spec.lastIndexOf('=') + 1))) {
        changed.add(dir + "/ (" + (i >= jarDirs ? ".jar or .aar " : "") + "files added or removed)");
      }
    }
    List<String> plugins = new ArrayList<>();
    // Plugins of the pin whose package the lock holds at the pinned version but whose Bazel target
    // declares no Android side: pinning again cannot change what Gradle reads from the pubspec.
    List<String> unseen = new ArrayList<>();
    // Plugins whose Bazel target declares an Android side that Gradle did not see when it wrote the pin,
    // although the lock held the package at this version then: its pubspec has none (an overlay adds
    // one), so pinning again cannot add it.
    List<String> added = new ArrayList<>();
    java.util.Map<String, String> pinPackages = new java.util.TreeMap<>();
    for (String p : a.all("--pin-package")) pinPackages.put(p.split(" ", 2)[0], p.contains(" ") ? p.split(" ", 2)[1] : "");
    boolean recorded = a.has("--pin-records-packages");
    if (a.has("--plugin-list")) {
      java.util.Map<String, String> pinned = new java.util.TreeMap<>();
      for (String p : a.all("--plugin")) pinned.put(p.split(" ", 2)[0], p.contains(" ") ? p.split(" ", 2)[1] : "");
      java.util.Map<String, String> now = new java.util.TreeMap<>();
      // Packages of the lock the list does not cover (those only dev dependencies reach, which the
      // app does not build): a pinned plugin among them is taken as it is.
      java.util.Set<String> uncovered = new java.util.TreeSet<>();
      // Every package of the lock the list covers, at its version, whatever its Bazel target says
      // of an Android side.
      java.util.Map<String, String> held = new java.util.TreeMap<>();
      // The first line says whether the list is every plugin of the app's lock (`complete`) or only
      // those the app depends on (`partial`: the pin may hold more).
      List<String> lines = Files.readAllLines(Paths.get(a.one("--plugin-list")));
      boolean complete = !lines.isEmpty() && lines.get(0).equals("complete");
      for (String line : lines.subList(Math.min(1, lines.size()), lines.size())) {
        if (line.startsWith("~")) uncovered.add(line.substring(1).trim());
        else if (line.startsWith("=")) held.put(line.substring(1).split(" ", 2)[0], line.contains(" ") ? line.split(" ", 2)[1] : "");
        else if (!line.isBlank()) now.put(line.split(" ", 2)[0], line.contains(" ") ? line.split(" ", 2)[1] : "");
      }
      java.util.Set<String> names = new java.util.TreeSet<>(pinned.keySet());
      names.addAll(now.keySet());
      for (String name : names) {
        String was = pinned.get(name);
        String is = now.get(name);
        if (was == null) {
          String pinnedAt = pinPackages.get(name);
          boolean sameVersion = pinnedAt != null && samePluginSpec(pinnedAt, is);
          if (recorded && sameVersion) added.add(name + " " + is);
          else plugins.add(name + " " + is + " (not in the pin)");
        } else if (is == null) {
          String locked = held.get(name);
          if (uncovered.contains(name)) continue;
          if (locked != null && !samePluginSpec(locked, was)) {
            plugins.add(name + " " + locked + " (the pin has " + was + ")");
          } else if (locked != null) {
            unseen.add(name + " " + was);
          } else if (complete) {
            plugins.add(name + " " + was + " (in the pin, no longer in pubspec.lock)");
          }
        } else if (!samePluginSpec(was, is)) {
          // A package whose target states no version (one the workspace writes itself) is known by name.
          plugins.add(name + " " + is + " (the pin has " + was + ")");
        }
      }
    }
    if (!unseen.isEmpty()) {
      err.println(a.one("--model") + " has plugins with an Android side whose Bazel targets declare none:");
      for (String p : unseen) err.println("  " + p);
      err.println("Their pubspec gives Gradle an Android side, so pinning again keeps them. If an overlay");
      err.println("replaces a package's BUILD file, give its flutter_plugin the pubspec's `android` platform;");
      err.println("if the package's own pubspec no longer has one, pin again:");
      err.println("  " + a.one("--pin"));
    }
    if (!added.isEmpty()) {
      err.println(a.one("--model") + " has no Android side for plugins whose Bazel targets declare one:");
      for (String p : added) err.println("  " + p);
      err.println("Gradle saw each at this version with no Android side in its pubspec, so pinning again");
      err.println("does not add one. If an overlay replaces a package's BUILD file, take `android` out of its");
      err.println("flutter_plugin's platforms; if the package's own pubspec now has one (a path package edited");
      err.println("at the same version), pin again:");
      err.println("  " + a.one("--pin"));
    }
    // Pinning again fixes neither of those: say so without asking for it.
    if (changed.isEmpty() && plugins.isEmpty() && !(unseen.isEmpty() && added.isEmpty())) return 1;
    if (!changed.isEmpty() || !plugins.isEmpty()) {
      if (!changed.isEmpty()) {
        err.println(a.one("--model") + " is stale: it was written by Gradle for other contents of");
        for (String c : changed) err.println("  " + c);
      }
      if (!plugins.isEmpty()) {
        err.println(a.one("--model") + " is stale: pubspec.lock has other plugins with an Android side than it was written for");
        for (String p : plugins) err.println("  " + p);
      }
      err.println("Pin again and commit the result:");
      err.println("  " + a.one("--pin"));
      err.println("See https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#keep-the-pin-fresh");
      return 1;
    }
    Path out = Paths.get(a.one("--out"));
    Files.writeString(out, "ok\n");
    return 0;
  }

  /**
   * Whether the list of a directory has the file, a path in it, as model.init.gradle writes the list:
   * nothing hidden and nothing of `build` folders; of build logic nothing of `bin` and `out` folders
   * either, and of a directory of libraries only .jar and .aar files.
   */
  private static boolean listed(String path, boolean jars) {
    String[] parts = path.split("/");
    for (int i = 0; i < parts.length; i++) {
      if (parts[i].startsWith(".")) return false;
      if (i < parts.length - 1 && (parts[i].equals("build") || !jars && (parts[i].equals("bin") || parts[i].equals("out")))) return false;
    }
    return !jars || path.endsWith(".jar") || path.endsWith(".aar");
  }

  /** Whether two `<version>[ <commit>]` specs agree (absent version or absent commit on either side stays compatible). */
  static boolean samePluginSpec(String a, String b) {
    int sa = a.indexOf(' ');
    int sb = b.indexOf(' ');
    String va = sa < 0 ? a : a.substring(0, sa);
    String vb = sb < 0 ? b : b.substring(0, sb);
    if (!va.isEmpty() && !vb.isEmpty() && !va.equals(vb)) return false;
    String ra = sa < 0 ? "" : a.substring(sa + 1);
    String rb = sb < 0 ? "" : b.substring(sb + 1);
    if (!ra.isEmpty() && !rb.isEmpty() && !ra.equals(rb)) return false;
    return true;
  }

  /** Adds the input's path to `changed` when the file differs from what the pin recorded. */
  private static void changed(String spec, List<String> changed) throws Exception {
    String[] p = spec.split("=", 3);
    changed(p[0], p[1], p[2], changed);
  }

  private static void changed(String name, String expected, String file, List<String> changed) throws Exception {
    boolean present = !file.isEmpty() && Files.isRegularFile(Paths.get(file));
    if (expected.equals("absent")) {
      if (present) changed.add(name + " (added)");
      return;
    }
    if (!present) {
      changed.add(name + " (removed)");
      return;
    }
    MessageDigest md = MessageDigest.getInstance("SHA-256");
    String sha = HexFormat.of().formatHex(md.digest(Files.readAllBytes(Paths.get(file))));
    if (!sha.equals(expected)) changed.add(name);
  }
}
