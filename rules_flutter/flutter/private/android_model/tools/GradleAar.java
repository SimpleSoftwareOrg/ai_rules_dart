// The escape hatch: one plugin project built by Gradle itself.
//
// `gradle-aar --android <dir> --project :name --variant debug --init <script> --classes out.jar
//  --manifest out.xml --rtxt out.txt --res <dir> --assets <dir> --proguard out.txt --baseline-profile out.txt
//  [--jni <abi>=<dir>]...`
//
// Runs the app's Gradle wrapper for that project's AAR and unpacks it into the declared outputs. It is
// what the model cannot express (a Gradle plugin that generates code, say) that makes a project take
// this path; everything else about the project (its classpath, its place in the app) still comes from
// the pin. Gradle runs with `--offline`: what it needs was resolved when the model was pinned.
//
// What AGP packs into an AAR beyond classes.jar is kept as the app would get it from the AAR:
//  - `libs/*.jar` go into classes.jar (one program, dexed with it), the first jar to define an entry
//    winning, manifests and signatures dropped, the files of `META-INF/services` and the shrinker
//    rules of `META-INF/proguard` and `META-INF/com.android.tools` joined;
//  - `proguard.txt` (the library's consumer rules) and `baseline-prof.txt` (its baseline profile) go
//    to `--proguard` and `--baseline-profile`, for R8 and the profile compiler of a release build; an
//    AAR without one gives an empty file;
//  - `jni/<abi>/*.so` go to the directory given for that ABI by `--jni` (an ABI of the AAR that the
//    app does not ship is left out); the app packages them as `lib/<abi>/*.so`.
// Any other entry is reported as a warning, except those in IGNORED, which the app does not use.
//
// Gradle runs one at a time on a machine (an exclusive lock on a file of the Gradle user home) and
// without a daemon: runs that overlap fight for the user home's journal cache, and a daemon that
// idles out while a client waits for that lock leaves the client timing out. Its client JVM prefers
// IPv4, as the action's sanitised environment may reach it with `localhost` resolving to IPv6 first,
// which the daemon it started does not listen on.
package rules_flutter.android;

import java.io.IOException;
import java.io.InputStream;
import java.io.PrintStream;
import java.io.ByteArrayOutputStream;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

final class GradleAar {
  private static final Object IN_PROCESS = new Object();
  private static final String IPV4 = "-Djava.net.preferIPv4Stack=true";

  /** AAR entries (a name, or a directory ending in `/`) left out on purpose, each with the reason. */
  static final Map<String, String> IGNORED = Map.of(
      "lint.jar", "lint checks for the projects that use the library; no build output",
      "annotations.zip", "external annotations for IDEs and lint",
      "public.txt", "the resources the library makes public, which only lint and the IDE enforce",
      "prefab/", "headers and libraries for the native builds of consumers; the libraries the app ships are in jni/",
      "META-INF/com/android/build/gradle/aar-metadata.properties", "the checks AGP makes of the consuming build (compile SDK, AGP version); the pin was made by that build");

  static int run(List<String> args, PrintStream err) throws Exception {
    return run(args, err, System.getenv());
  }

  static int run(List<String> args, PrintStream err, Map<String, String> env) throws Exception {
    ToolArgs a = new ToolArgs(args, List.of());
    Path android = Paths.get(a.one("--android")).toRealPath();
    boolean windows = System.getProperty("os.name").toLowerCase().contains("windows");
    Path gradlew = android.resolve(windows ? "gradlew.bat" : "gradlew");
    if (!Files.isRegularFile(gradlew) || !Files.isRegularFile(android.resolve("local.properties"))) {
      err.println("Gradle builds project " + a.one("--project") + " (gradle_fallback), and " + android
          + " is not ready for it: run `flutter pub get` there, and the pin target once (it puts the Gradle wrapper in place)");
      return 1;
    }
    Map<String, Path> jni = new LinkedHashMap<>();
    for (String spec : a.all("--jni")) {
      int eq = spec.indexOf('=');
      if (eq <= 0) throw new IllegalArgumentException("--jni wants <abi>=<dir>, got " + spec);
      Path dir = Paths.get(spec.substring(eq + 1));
      Files.createDirectories(dir);
      jni.put(spec.substring(0, eq), dir);
    }
    Path aar = Paths.get(a.one("--classes")).toAbsolutePath().resolveSibling("fallback.aar");
    Files.deleteIfExists(aar);
    List<String> cmd = new ArrayList<>(List.of(
        gradlew.toString(), "-q", "--offline", "--no-daemon", "-I", Paths.get(a.one("--init")).toAbsolutePath().toString(),
        "rdfFallbackAar", "--no-configuration-cache",
        "-Prdf.fallback.project=" + a.one("--project"), "-Prdf.fallback.variant=" + a.one("--variant"),
        "-Prdf.fallback.out=" + aar));
    Map<String, String> childEnv = new LinkedHashMap<>(env);
    childEnv.put("GRADLE_OPTS", gradleOpts(env.get("GRADLE_OPTS")));
    StringBuilder output = new StringBuilder();
    int rc = runExclusive(cmd, android, childEnv, gradleHome(env), output);
    if (rc != 0 || !Files.isRegularFile(aar)) {
      err.print(output);
      err.println("Gradle failed to build project " + a.one("--project") + " (gradle_fallback)");
      return 1;
    }
    Path res = Paths.get(a.one("--res"));
    Path assets = Paths.get(a.one("--assets"));
    Files.createDirectories(res);
    Files.createDirectories(assets);
    Path classesJar = Paths.get(a.one("--classes"));
    List<String> bundled = new ArrayList<>();
    boolean classes = false;
    boolean rtxt = false;
    boolean proguard = false;
    boolean profile = false;
    try (ZipFile z = new ZipFile(aar.toFile())) {
      for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements();) {
        ZipEntry entry = e.nextElement();
        String n = entry.getName();
        if (entry.isDirectory()) continue;
        Path to = null;
        if (n.equals("classes.jar")) {
          to = classesJar;
          classes = true;
        } else if (n.equals("AndroidManifest.xml")) {
          to = Paths.get(a.one("--manifest"));
        } else if (n.equals("R.txt")) {
          to = Paths.get(a.one("--rtxt"));
          rtxt = true;
        } else if (n.equals("proguard.txt")) {
          to = Paths.get(a.one("--proguard"));
          proguard = true;
        } else if (n.equals("baseline-prof.txt")) {
          to = Paths.get(a.one("--baseline-profile"));
          profile = true;
        } else if (n.startsWith("res/")) {
          to = res.resolve(n.substring(4));
        } else if (n.startsWith("assets/")) {
          to = assets.resolve(n.substring(7));
        } else if (n.startsWith("libs/") && n.endsWith(".jar")) {
          bundled.add(n);
        } else if (n.startsWith("jni/")) {
          to = jniTarget(n, jni);
          if (to == null && !isAbiFile(n)) {
            err.println("project " + a.one("--project") + " (gradle_fallback): its AAR holds " + n
                + ", which is not jni/<abi>/<file>, so it cannot be packaged as lib/<abi>/<file>");
            return 1;
          }
        } else if (ignored(n) == null) {
          err.println("warning: project " + a.one("--project") + " (gradle_fallback): its AAR holds " + n
              + ", which the app does not use");
        }
        if (to == null) continue;
        if (to.getParent() != null) Files.createDirectories(to.getParent());
        try (InputStream in = z.getInputStream(entry)) {
          Files.copy(in, to, StandardCopyOption.REPLACE_EXISTING);
        }
      }
      if (!classes) writeEmptyJar(classesJar);
      if (!bundled.isEmpty()) {
        Collections.sort(bundled);
        mergeJars(classesJar, z, bundled, aar.resolveSibling("bundled.jar"));
      }
    }
    if (!rtxt) Files.writeString(Paths.get(a.one("--rtxt")), "");
    if (!proguard) Files.writeString(Paths.get(a.one("--proguard")), "");
    if (!profile) Files.writeString(Paths.get(a.one("--baseline-profile")), "");
    Files.delete(aar);
    return 0;
  }

  /** Why an AAR entry is left out on purpose, or null when it is not. */
  static String ignored(String n) {
    for (Map.Entry<String, String> e : IGNORED.entrySet()) {
      String k = e.getKey();
      if (k.endsWith("/") ? n.startsWith(k) : n.equals(k)) return e.getValue();
    }
    return null;
  }

  /** `GRADLE_OPTS` for the client JVM: the caller's, and IPv4 unless the caller chose a stack. */
  static String gradleOpts(String given) {
    if (given == null || given.isBlank()) return IPV4;
    return given.contains("java.net.preferIPv") ? given : given + " " + IPV4;
  }

  /** The Gradle user home, where the machine-wide lock is: where Gradle puts the caches it would fight over. */
  static Path gradleHome(Map<String, String> env) {
    String home = env.get("GRADLE_USER_HOME");
    if (home != null && !home.isBlank()) return Paths.get(home);
    return Paths.get(System.getProperty("user.home"), ".gradle");
  }

  private static int runExclusive(List<String> cmd, Path dir, Map<String, String> env, Path home, StringBuilder output)
      throws IOException, InterruptedException {
    Files.createDirectories(home);
    // One lock per process too: a file lock held by this JVM cannot be taken again by it.
    synchronized (IN_PROCESS) {
      try (FileChannel channel = FileChannel.open(home.resolve("rdf-gradle-aar.lock"), StandardOpenOption.CREATE, StandardOpenOption.WRITE);
          FileLock lock = channel.lock()) {
        ProcessBuilder pb = new ProcessBuilder(cmd).directory(dir.toFile()).redirectErrorStream(true);
        pb.environment().clear();
        pb.environment().putAll(env);
        Process p = pb.start();
        output.append(new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8));
        return p.waitFor();
      }
    }
  }

  /** Where `jni/<abi>/<file>` goes, or null: an ABI the app does not ship, or not such an entry. */
  private static Path jniTarget(String n, Map<String, Path> jni) {
    if (!isAbiFile(n)) return null;
    String[] parts = n.split("/");
    Path dir = jni.get(parts[1]);
    return dir == null ? null : dir.resolve(parts[2]);
  }

  private static boolean isAbiFile(String n) {
    String[] parts = n.split("/");
    return parts.length == 3 && !parts[1].isEmpty() && !parts[2].isEmpty();
  }

  private static void writeEmptyJar(Path jar) throws IOException {
    if (jar.getParent() != null) Files.createDirectories(jar.getParent());
    // A project without code: an empty jar.
    try (ZipOutputStream out = new ZipOutputStream(Files.newOutputStream(jar))) {
      out.finish();
    }
  }

  private static boolean dropped(String n) {
    if (n.equals("META-INF/MANIFEST.MF") || n.equals("META-INF/INDEX.LIST")) return true;
    return n.startsWith("META-INF/") && n.indexOf('/', 9) < 0
        && (n.endsWith(".SF") || n.endsWith(".RSA") || n.endsWith(".DSA") || n.endsWith(".EC"));
  }

  /**
   * Merges the AAR's bundled jars into `classes`, in place. The first jar to have an entry wins a
   * duplicate (classes.jar first, then the bundled jars by name); the lists of `META-INF/services` and
   * the shrinker rules (`META-INF/proguard`, `META-INF/com.android.tools`) are joined, as R8 would
   * read the rules of each jar; manifests and signatures are dropped (a merged jar is not a signed one). Entry times are
   * fixed, so the output depends only on the content.
   *
   * AGP picks the rules of each jar on its own: those under `META-INF/com.android.tools/r8*` when the
   * jar has any, else those under `META-INF/proguard`. The merged jar is read as one jar, so when any
   * jar has targeted rules, the `META-INF/proguard` rules of a jar without them move to
   * `META-INF/com.android.tools/r8/` (every R8 version) and those of a jar with them are left out.
   */
  static void mergeJars(Path classes, ZipFile aar, List<String> bundled, Path scratch) throws IOException {
    List<Path> all = new ArrayList<>();
    all.add(classes);
    for (int i = 0; i < bundled.size(); i++) {
      Path jar = scratch.resolveSibling(i + "-" + scratch.getFileName());
      try (InputStream in = aar.getInputStream(aar.getEntry(bundled.get(i)))) {
        Files.copy(in, jar, StandardCopyOption.REPLACE_EXISTING);
      }
      all.add(jar);
    }
    mergeJars(classes, all);
    for (Path jar : all.subList(1, all.size())) Files.deleteIfExists(jar);
  }

  static void mergeJars(Path classes, List<Path> jars) throws IOException {
    Path merged = classes.resolveSibling(classes.getFileName() + ".merged");
    Set<String> seen = new HashSet<>();
    Map<String, ByteArrayOutputStream> texts = new TreeMap<>();
    List<Boolean> targeted = new ArrayList<>();
    for (Path jar : jars) targeted.add(hasTargetedRules(jar));
    boolean anyTargeted = targeted.contains(true);
    try (ZipOutputStream out = new ZipOutputStream(Files.newOutputStream(merged))) {
      for (int j = 0; j < jars.size(); j++) {
        try (ZipFile z = new ZipFile(jars.get(j).toFile())) {
          for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements();) {
            ZipEntry entry = e.nextElement();
            String n = entry.getName();
            if (entry.isDirectory() || dropped(n)) continue;
            if (anyTargeted && n.startsWith(LEGACY_RULES)) {
              if (targeted.get(j)) continue;
              n = ALL_R8_RULES + n.substring(LEGACY_RULES.length());
            }
            if (joined(n)) {
              ByteArrayOutputStream list = texts.computeIfAbsent(n, k -> new ByteArrayOutputStream());
              try (InputStream in = z.getInputStream(entry)) {
                list.write(in.readAllBytes());
              }
              if (list.size() > 0 && list.toByteArray()[list.size() - 1] != '\n') list.write('\n');
              continue;
            }
            if (!seen.add(n)) continue;
            putEntry(out, n);
            try (InputStream in = z.getInputStream(entry)) {
              in.transferTo(out);
            }
            out.closeEntry();
          }
        }
      }
      for (Map.Entry<String, ByteArrayOutputStream> s : texts.entrySet()) {
        putEntry(out, s.getKey());
        out.write(s.getValue().toByteArray());
        out.closeEntry();
      }
    }
    Files.move(merged, classes, StandardCopyOption.REPLACE_EXISTING);
  }

  private static final String LEGACY_RULES = "META-INF/proguard/";
  private static final String TOOLS_RULES = "META-INF/com.android.tools/";
  private static final String ALL_R8_RULES = TOOLS_RULES + "r8/";

  /** Whether a jar has rules for R8 under `META-INF/com.android.tools/r8*`, which AGP then reads instead of `META-INF/proguard`. */
  private static boolean hasTargetedRules(Path jar) throws IOException {
    try (ZipFile z = new ZipFile(jar.toFile())) {
      for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements();) {
        ZipEntry entry = e.nextElement();
        String n = entry.getName();
        if (entry.isDirectory() || !n.startsWith(TOOLS_RULES)) continue;
        String[] parts = n.substring(TOOLS_RULES.length()).split("/", 2);
        if (parts.length == 2 && parts[0].startsWith("r8")) return true;
      }
    }
    return false;
  }

  /** Entries whose texts are joined when jars have them under the same name. */
  private static boolean joined(String n) {
    return n.startsWith("META-INF/services/") || n.startsWith(LEGACY_RULES) || n.startsWith(TOOLS_RULES);
  }

  private static void putEntry(ZipOutputStream out, String name) throws IOException {
    ZipEntry entry = new ZipEntry(name);
    // Local time, so the entry is the same in every time zone.
    entry.setTimeLocal(LocalDateTime.of(1980, 1, 1, 0, 0, 0));
    out.putNextEntry(entry);
  }
}
