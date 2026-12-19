// The Gradle fallback's tool (see GradleAar.java), checked on any host with a Unix shell: a fake
// `gradlew` stands in for Gradle and hands the tool an AAR the test made, so what the tool does with
// the AAR (bundled jars, native libraries, no code, consumer rules and baseline profile, entries it
// does not use), and how it runs Gradle (one at a time, without a
// daemon, with IPv4 for the client), is checked without Gradle or an Android SDK.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

public final class GradleAarTest {
  private static int failures = 0;

  private static void check(boolean ok, String what) {
    if (!ok) {
      System.err.println("FAIL: " + what);
      failures++;
    }
  }

  /** A zip of the given entries (name to content), in order. */
  private static byte[] zip(Map<String, byte[]> entries) throws Exception {
    ByteArrayOutputStream bytes = new ByteArrayOutputStream();
    try (ZipOutputStream out = new ZipOutputStream(bytes)) {
      for (Map.Entry<String, byte[]> e : entries.entrySet()) {
        ZipEntry z = new ZipEntry(e.getKey());
        z.setTimeLocal(LocalDateTime.of(2024, 5, 6, 7, 8, 10));
        out.putNextEntry(z);
        out.write(e.getValue());
        out.closeEntry();
      }
    }
    return bytes.toByteArray();
  }

  private static byte[] b(String s) {
    return s.getBytes(StandardCharsets.UTF_8);
  }

  private static Map<String, byte[]> entries(Object... kv) {
    Map<String, byte[]> m = new LinkedHashMap<>();
    for (int i = 0; i < kv.length; i += 2) m.put((String) kv[i], kv[i + 1] instanceof String ? b((String) kv[i + 1]) : (byte[]) kv[i + 1]);
    return m;
  }

  /** An app directory whose `gradlew` writes `aar` where it is told, and records how it was called. */
  private static Path android(Path root, byte[] aar, String pause) throws Exception {
    Path dir = Files.createDirectories(root.resolve("android"));
    Files.writeString(dir.resolve("local.properties"), "sdk.dir=/nowhere\n");
    Files.write(root.resolve("prepared.aar"), aar);
    Path script = dir.resolve("gradlew");
    Files.writeString(script, String.join("\n",
        "#!/bin/sh",
        "for a in \"$@\"; do case \"$a\" in -Prdf.fallback.out=*) out=\"${a#-Prdf.fallback.out=}\";; esac; done",
        "echo start >> '" + root.resolve("events") + "'",
        "echo \"$@\" > '" + root.resolve("argv") + "'",
        "echo \"$GRADLE_OPTS\" > '" + root.resolve("gradle_opts") + "'",
        "echo \"$KEPT\" > '" + root.resolve("kept") + "'",
        pause,
        "cp '" + root.resolve("prepared.aar") + "' \"$out\"",
        "echo end >> '" + root.resolve("events") + "'",
        ""));
    Files.setPosixFilePermissions(script, PosixFilePermissions.fromString("rwxr-xr-x"));
    return dir;
  }

  private static List<String> args(Path root, Path android, String name, String... more) throws Exception {
    // Bazel creates the directory of a declared output.
    Path out = Files.createDirectories(root.resolve(name));
    List<String> a = new ArrayList<>(List.of(
        "--android", android.toString(), "--project", ":plugin", "--variant", "debug",
        "--init", root.resolve("init.gradle").toString(),
        "--classes", out.resolve("classes.jar").toString(), "--manifest", out.resolve("AndroidManifest.xml").toString(),
        "--rtxt", out.resolve("R.txt").toString(), "--res", out.resolve("res").toString(), "--assets", out.resolve("assets").toString(),
        "--proguard", out.resolve("proguard.txt").toString(), "--baseline-profile", out.resolve("baseline-prof.txt").toString()));
    a.addAll(Arrays.asList(more));
    return a;
  }

  private static Map<String, String> env(Path root, String gradleOpts) {
    Map<String, String> env = new LinkedHashMap<>();
    env.put("PATH", System.getenv("PATH"));
    env.put("GRADLE_USER_HOME", root.resolve("home").toString());
    env.put("KEPT", "kept-value");
    if (gradleOpts != null) env.put("GRADLE_OPTS", gradleOpts);
    return env;
  }

  private static int run(List<String> args, Map<String, String> env, StringBuilder err) throws Exception {
    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    int rc = GradleAar.run(args, new PrintStream(buf, true, StandardCharsets.UTF_8), env);
    err.append(buf.toString(StandardCharsets.UTF_8));
    return rc;
  }

  private static Map<String, String> read(Path jar) throws Exception {
    Map<String, String> m = new LinkedHashMap<>();
    try (ZipFile z = new ZipFile(jar.toFile())) {
      for (var e = z.entries(); e.hasMoreElements();) {
        ZipEntry entry = e.nextElement();
        m.put(entry.getName(), new String(z.getInputStream(entry).readAllBytes(), StandardCharsets.UTF_8));
      }
    }
    return m;
  }

  private static void bundledJars(Path tmp) throws Exception {
    Path root = Files.createDirectories(tmp.resolve("jars"));
    byte[] aar = zip(entries(
        "AndroidManifest.xml", "<manifest/>",
        "classes.jar", zip(entries("p/Own.class", "own", "p/Both.class", "from-classes", "META-INF/services/p.Spi", "p.Own")),
        "libs/b.jar", zip(entries("p/Both.class", "from-b", "p/OnlyB.class", "b", "META-INF/MANIFEST.MF", "Manifest-Version: 1.0",
            "META-INF/X.SF", "sig", "META-INF/X.RSA", "sig", "META-INF/services/p.Spi", "p.B")),
        "libs/a.jar", zip(entries("p/Both.class", "from-a", "p/OnlyA.class", "a", "META-INF/MANIFEST.MF", "x",
            "META-INF/services/p.Spi", "p.A\n", "META-INF/maven/p/pom.properties", "kept")),
        "R.txt", ""));
    Path android = android(root, aar, "");
    StringBuilder err = new StringBuilder();
    check(run(args(root, android, "out"), env(root, null), err) == 0, "an AAR with libs/*.jar builds: " + err);
    Map<String, String> merged = read(root.resolve("out/classes.jar"));
    check("from-classes".equals(merged.get("p/Both.class")), "classes.jar wins a duplicate, got " + merged);
    check(merged.containsKey("p/Own.class") && merged.containsKey("p/OnlyA.class") && merged.containsKey("p/OnlyB.class"),
        "every class is in the merged jar: " + merged.keySet());
    check(!merged.containsKey("META-INF/MANIFEST.MF") && !merged.containsKey("META-INF/X.SF") && !merged.containsKey("META-INF/X.RSA"),
        "manifests and signatures are dropped: " + merged.keySet());
    check("p.Own\np.A\np.B\n".equals(merged.get("META-INF/services/p.Spi")), "service lists are joined in jar order (a before b), got " + merged.get("META-INF/services/p.Spi"));
    check("kept".equals(merged.get("META-INF/maven/p/pom.properties")), "other resources stay");
    try (ZipFile z = new ZipFile(root.resolve("out/classes.jar").toFile())) {
      for (var e = z.entries(); e.hasMoreElements();) {
        ZipEntry entry = e.nextElement();
        check(entry.getTimeLocal().equals(LocalDateTime.of(1980, 1, 1, 0, 0, 0)), "entry time of " + entry.getName() + " is fixed: " + entry.getTimeLocal());
      }
    }
    byte[] first = Files.readAllBytes(root.resolve("out/classes.jar"));
    check(run(args(root, android, "out2"), env(root, null), new StringBuilder()) == 0, "second run");
    check(Arrays.equals(first, Files.readAllBytes(root.resolve("out2/classes.jar"))), "the merged jar depends only on the content");
    try (var files = Files.list(root.resolve("out"))) {
      check(files.noneMatch(f -> f.getFileName().toString().contains("bundled")), "no scratch jar is left in the output directory");
    }
  }

  // Shrinker rules in two bundled jars under one name: R8 would read both, so both are in the merged jar.
  // AGP picks each jar's rules on its own (`com.android.tools/r8*` if it has any, else `proguard`),
  // and the merged jar keeps that choice.
  private static void bundledRules(Path tmp) throws Exception {
    Map<String, String> merged = mergedRules(tmp, "legacy",
        zip(entries("p/Own.class", "own", "META-INF/proguard/p.pro", "-keep class p.Own")),
        zip(entries("p/A.class", "a", "META-INF/proguard/p.pro", "-keep class p.A\n")),
        zip(entries("p/B.class", "b", "META-INF/proguard/p.pro", "-keep class p.B")));
    check("-keep class p.Own\n-keep class p.A\n-keep class p.B\n".equals(merged.get("META-INF/proguard/p.pro")),
        "rule files of one name are joined in jar order, got " + merged);

    merged = mergedRules(tmp, "targeted",
        zip(entries("p/Own.class", "own")),
        zip(entries("p/A.class", "a", "META-INF/com.android.tools/r8/p.pro", "-keep class p.A8")),
        zip(entries("p/B.class", "b", "META-INF/com.android.tools/r8/p.pro", "-keep class p.B8")));
    check("-keep class p.A8\n-keep class p.B8\n".equals(merged.get("META-INF/com.android.tools/r8/p.pro")),
        "targeted rule files of one name are joined, got " + merged);

    // One jar with only META-INF/proguard rules, another with only com.android.tools/r8 rules: R8
    // reads both. In one jar the targeted rules would hide the others, so those move beside them.
    merged = mergedRules(tmp, "mixed",
        zip(entries("p/Own.class", "own")),
        zip(entries("p/A.class", "a", "META-INF/proguard/a.pro", "-keep class p.A")),
        zip(entries("p/B.class", "b", "META-INF/com.android.tools/r8/b.pro", "-keep class p.B8")));
    check("-keep class p.A\n".equals(merged.get("META-INF/com.android.tools/r8/a.pro")),
        "the proguard rules of a jar without targeted rules stay for every R8, got " + merged);
    check("-keep class p.B8\n".equals(merged.get("META-INF/com.android.tools/r8/b.pro")), "the targeted rules stay, got " + merged);
    check(merged.keySet().stream().noneMatch(n -> n.startsWith("META-INF/proguard/")), "no rule is left where R8 would not read it: " + merged.keySet());

    // A jar with both kinds: AGP reads only its targeted rules, and so does R8 after the merge.
    merged = mergedRules(tmp, "both",
        zip(entries("p/Own.class", "own", "META-INF/proguard/own.pro", "-keep class p.Own")),
        zip(entries("p/A.class", "a", "META-INF/proguard/a.pro", "-keep class p.ALegacy",
            "META-INF/com.android.tools/r8-from-8.0.0/a.pro", "-keep class p.A8")));
    check("-keep class p.Own\n".equals(merged.get("META-INF/com.android.tools/r8/own.pro")), "a jar without targeted rules keeps its rules, got " + merged);
    check("-keep class p.A8\n".equals(merged.get("META-INF/com.android.tools/r8-from-8.0.0/a.pro")), "a jar's targeted rules stay, got " + merged);
    check(!merged.containsValue("-keep class p.ALegacy\n") && !merged.containsValue("-keep class p.ALegacy"),
        "the proguard rules of a jar with targeted rules are left out, as AGP leaves them: " + merged);
  }

  /** The `META-INF` rule entries of the classes jar the tool makes from these classes.jar and libs/a.jar, libs/b.jar (if given). */
  private static Map<String, String> mergedRules(Path tmp, String name, byte[] classes, byte[] a, byte[]... b) throws Exception {
    Path root = Files.createDirectories(tmp.resolve("rules-" + name));
    Map<String, byte[]> e = entries("AndroidManifest.xml", "<manifest/>", "classes.jar", classes, "libs/a.jar", a);
    if (b.length > 0) e.put("libs/b.jar", b[0]);
    Path android = android(root, zip(e), "");
    StringBuilder err = new StringBuilder();
    check(run(args(root, android, "out"), env(root, null), err) == 0, "an AAR with rules in its jars builds (" + name + "): " + err);
    Map<String, String> rules = new TreeMap<>();
    read(root.resolve("out/classes.jar")).forEach((k, v) -> {
      if (k.startsWith("META-INF/proguard/") || k.startsWith("META-INF/com.android.tools/")) rules.put(k, v);
    });
    return rules;
  }

  // proguard.txt and baseline-prof.txt reach their outputs; an AAR without them gives empty files;
  // an entry the tool does not know is named in a warning, one it leaves out on purpose is not.
  private static void rulesAndProfile(Path tmp) throws Exception {
    Path root = Files.createDirectories(tmp.resolve("consumer"));
    byte[] aar = zip(entries(
        "AndroidManifest.xml", "<manifest/>",
        "classes.jar", zip(entries("p/Own.class", "own")),
        "proguard.txt", "-keep class p.Own { *; }\n",
        "baseline-prof.txt", "HSPLp/Own;-><init>()V\n",
        "navigation.json", "[]",
        "lint.jar", "lint",
        "prefab/prefab.json", "{}",
        "META-INF/com/android/build/gradle/aar-metadata.properties", "aarFormatVersion=1.0"));
    Path android = android(root, aar, "");
    StringBuilder err = new StringBuilder();
    check(run(args(root, android, "out"), env(root, null), err) == 0, "an AAR with consumer rules and a profile builds: " + err);
    check(Files.readString(root.resolve("out/proguard.txt")).equals("-keep class p.Own { *; }\n"), "proguard.txt is the consumer rules output");
    check(Files.readString(root.resolve("out/baseline-prof.txt")).equals("HSPLp/Own;-><init>()V\n"), "baseline-prof.txt is the profile output");
    check(err.toString().contains("warning: project :plugin (gradle_fallback): its AAR holds navigation.json"), "an unknown entry is named in a warning: " + err);
    check(!err.toString().contains("lint.jar") && !err.toString().contains("prefab") && !err.toString().contains("aar-metadata"),
        "entries left out on purpose are not warned about: " + err);
    for (String n : List.of("lint.jar", "annotations.zip", "public.txt", "prefab/x", "META-INF/com/android/build/gradle/aar-metadata.properties")) {
      check(GradleAar.ignored(n) != null, n + " is left out on purpose, with a reason");
    }
    check(GradleAar.ignored("navigation.json") == null && GradleAar.ignored("prefabs") == null, "other entries are not");

    Path bare = Files.createDirectories(tmp.resolve("bare"));
    Path bareAndroid = android(bare, zip(entries("AndroidManifest.xml", "<manifest/>")), "");
    StringBuilder bareErr = new StringBuilder();
    check(run(args(bare, bareAndroid, "out"), env(bare, null), bareErr) == 0, "an AAR without rules or a profile builds: " + bareErr);
    check(Files.readString(bare.resolve("out/proguard.txt")).isEmpty() && Files.readString(bare.resolve("out/baseline-prof.txt")).isEmpty(),
        "an AAR without rules or a profile gives empty files");
    check(bareErr.toString().isEmpty(), "a plain AAR gives no warning: " + bareErr);
  }

  private static void nativeLibraries(Path tmp) throws Exception {
    Path root = Files.createDirectories(tmp.resolve("jni"));
    byte[] aar = zip(entries(
        "AndroidManifest.xml", "<manifest/>",
        "jni/arm64-v8a/libvendor.so", "arm64", "jni/arm64-v8a/libother.so", "arm64-other",
        "jni/x86_64/libvendor.so", "x86_64", "jni/x86/libvendor.so", "x86"));
    Path android = android(root, aar, "");
    Path arm = root.resolve("jni-arm64-v8a");
    Path x64 = root.resolve("jni-x86_64");
    StringBuilder err = new StringBuilder();
    List<String> args = args(root, android, "out", "--jni", "arm64-v8a=" + arm, "--jni", "x86_64=" + x64);
    check(run(args, env(root, null), err) == 0, "an AAR with jni/<abi>/*.so builds: " + err);
    check("arm64".equals(Files.readString(arm.resolve("libvendor.so"))) && "arm64-other".equals(Files.readString(arm.resolve("libother.so"))),
        "the libraries of arm64-v8a are in its directory");
    check("x86_64".equals(Files.readString(x64.resolve("libvendor.so"))), "the library of x86_64 is in its directory");
    try (var files = Files.walk(root.resolve("out"))) {
      check(files.noneMatch(f -> f.getFileName().toString().equals("libvendor.so")), "a library is in no other output");
    }
    check(read(root.resolve("out/classes.jar")).isEmpty(), "a project without code gets an empty, valid jar");

    // An AAR with nothing but a native library for an ABI the app does not ship: the directories stay empty.
    Path none = root.resolve("jni-none");
    check(run(args(root, android, "out3", "--jni", "armeabi-v7a=" + none), env(root, null), new StringBuilder()) == 0, "an ABI the app does not ship is left out");
    try (var files = Files.list(none)) {
      check(files.findAny().isEmpty(), "nothing of an ABI the app does not ship is kept");
    }

    // An entry that is not jni/<abi>/<file> cannot become lib/<abi>/<file>.
    Path bad = Files.createDirectories(tmp.resolve("jnibad"));
    Path badAndroid = android(bad, zip(entries("AndroidManifest.xml", "<manifest/>", "jni/libloose.so", "x")), "");
    StringBuilder badErr = new StringBuilder();
    check(run(args(bad, badAndroid, "out", "--jni", "arm64-v8a=" + bad.resolve("d")), env(bad, null), badErr) == 1, "a loose jni/ file is refused");
    check(badErr.toString().contains("jni/libloose.so"), "the message names the entry: " + badErr);
  }

  private static void gradleRun(Path tmp) throws Exception {
    Path root = Files.createDirectories(tmp.resolve("env"));
    Path android = android(root, zip(entries("AndroidManifest.xml", "<manifest/>")), "");
    check(run(args(root, android, "out"), env(root, null), new StringBuilder()) == 0, "run without GRADLE_OPTS");
    check(Files.readString(root.resolve("gradle_opts")).trim().equals("-Djava.net.preferIPv4Stack=true"), "the client prefers IPv4: " + Files.readString(root.resolve("gradle_opts")));
    check(Files.readString(root.resolve("argv")).contains("--no-daemon"), "Gradle runs without a daemon: " + Files.readString(root.resolve("argv")));
    check(Files.readString(root.resolve("kept")).trim().equals("kept-value"), "the action's environment reaches Gradle");
    check(Files.isRegularFile(root.resolve("home/rdf-gradle-aar.lock")), "the lock is a file of the Gradle user home");
    check(GradleAar.gradleOpts("-Xmx1g").equals("-Xmx1g -Djava.net.preferIPv4Stack=true"), "the caller's GRADLE_OPTS stay");
    check(GradleAar.gradleOpts("-Djava.net.preferIPv6Addresses=true").equals("-Djava.net.preferIPv6Addresses=true"), "a stack the caller chose stays");
    check(GradleAar.gradleOpts("  ").equals("-Djava.net.preferIPv4Stack=true"), "a blank GRADLE_OPTS is replaced");
    check(GradleAar.gradleHome(Map.of("GRADLE_USER_HOME", "/x/y")).toString().equals("/x/y"), "GRADLE_USER_HOME is the Gradle home");
    check(GradleAar.gradleHome(Map.of()).endsWith(".gradle"), "the default Gradle home is ~/.gradle");
  }

  private static void serialised(Path tmp) throws Exception {
    Path root = Files.createDirectories(tmp.resolve("lock"));
    Path android = android(root, zip(entries("AndroidManifest.xml", "<manifest/>")), "sleep 1");
    AtomicInteger bad = new AtomicInteger();
    List<Thread> threads = new ArrayList<>();
    for (int i = 0; i < 3; i++) {
      String name = "out" + i;
      Thread t = new Thread(() -> {
        try {
          if (run(args(root, android, name), env(root, null), new StringBuilder()) != 0) bad.incrementAndGet();
        } catch (Exception e) {
          bad.incrementAndGet();
        }
      });
      threads.add(t);
      t.start();
    }
    for (Thread t : threads) t.join();
    check(bad.get() == 0, "three overlapping runs all succeed");
    List<String> events = Files.readAllLines(root.resolve("events"));
    check(events.equals(List.of("start", "end", "start", "end", "start", "end")), "Gradle runs do not overlap: " + events);
  }

  private static void failure(Path tmp) throws Exception {
    Path root = Files.createDirectories(tmp.resolve("fail"));
    Path android = android(root, new byte[0], "echo boom; exit 3");
    StringBuilder err = new StringBuilder();
    check(run(args(root, android, "out"), env(root, null), err) == 1, "a failing Gradle run fails the tool");
    check(err.toString().contains("boom") && err.toString().contains("Gradle failed to build project :plugin"), "the message names what failed: " + err);
  }

  public static void main(String[] args) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("windows")) {
      System.out.println("skipped: the fake gradlew is a shell script");
      return;
    }
    Path tmp = Files.createTempDirectory("gradle-aar-test");
    bundledJars(tmp);
    bundledRules(tmp);
    rulesAndProfile(tmp);
    nativeLibraries(tmp);
    gradleRun(tmp);
    serialised(tmp);
    failure(tmp);
    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
