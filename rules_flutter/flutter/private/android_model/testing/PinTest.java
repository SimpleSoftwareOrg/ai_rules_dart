// What `android_pin --check` compares (see Pin.java), checked on any host: the pin file without the
// lock's packages, so a change to a package that is Dart only, or a pin written before the list
// existed, needs no new pin. And the version markers in local.properties for the time of the Gradle
// run (see PinVersion.java): what the file holds then, and that it has its own bytes afterwards, also
// when the run exits early, is killed, or another run is going on.
package rules_flutter.android;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.List;
import java.util.Properties;
import java.util.concurrent.TimeUnit;

public final class PinTest {
  private static int failures = 0;

  private static void expect(String name, boolean ok) {
    if (!ok) {
      System.err.println("FAIL: " + name);
      failures++;
    }
  }

  private static String pin(String lockPackages) {
    return "{\n"
        + "    \"android_plugins\": [\n        \"camera_android 0.10.9\"\n    ],\n"
        + "    \"inputs\": {\n        \"android/build.gradle.kts\": \"00\"\n    },\n"
        + (lockPackages == null ? "" : "    \"lock_packages\": [" + lockPackages + "],\n")
        + "    \"schema\": 4\n"
        + "}\n";
  }

  /** `init_scripts` of the pin target: each is a `-I <absolute path>` for Gradle, in order; a missing file fails. */
  private static void extraInits() {
    try {
      java.nio.file.Path dir = java.nio.file.Files.createTempDirectory("pin_test");
      java.nio.file.Path a = java.nio.file.Files.writeString(dir.resolve("a.init.gradle"), "// a\n");
      java.nio.file.Path b = java.nio.file.Files.writeString(dir.resolve("b.init.gradle"), "// b\n");
      expect("no scripts, no arguments", Pin.extraInitArgs(java.util.List.of()).isEmpty());
      expect(
          "each script is -I and its absolute path, in order",
          Pin.extraInitArgs(java.util.List.of(a.toString(), b.toString()))
              .equals(java.util.List.of("-I", a.toString(), "-I", b.toString())));
      try {
        Pin.extraInitArgs(java.util.List.of(dir.resolve("missing.init.gradle").toString()));
        expect("a missing script fails", false);
      } catch (IllegalArgumentException e) {
        expect("a missing script is named", e.getMessage().contains("missing.init.gradle is not a file"));
      }
    } catch (java.io.IOException e) {
      throw new java.io.UncheckedIOException(e);
    }
  }

  private static final String SDK = "flutter.sdk=/opt/flutter\nsdk.dir=/opt/android-sdk\n";

  /** The markers replace the version lines where they are; every other byte stays. */
  private static void markers() {
    String code = "flutter.versionCode=1073741823";
    String name = "flutter.versionName=@pubspec.version@";
    expect("no version lines: both are added", PinVersion.withMarkers(SDK).equals(SDK + code + "\n" + name + "\n"));
    expect("no line end at the end: one is added first", PinVersion.withMarkers("flutter.sdk=/opt/flutter").equals("flutter.sdk=/opt/flutter\n" + code + "\n" + name + "\n"));
    expect("an empty file gets both", PinVersion.withMarkers("").equals(code + "\n" + name + "\n"));
    expect(
        "an old version is replaced in place",
        PinVersion.withMarkers("flutter.versionName=2.3.4\nflutter.sdk=/opt/flutter\nflutter.versionCode=56\n")
            .equals(name + "\nflutter.sdk=/opt/flutter\n" + code + "\n"));
    expect(
        "Windows line ends are kept, also on added lines",
        PinVersion.withMarkers("flutter.sdk=C:\\\\flutter\r\nflutter.versionCode=56\r\n")
            .equals("flutter.sdk=C:\\\\flutter\r\n" + code + "\r\n" + name + "\r\n"));
    expect(
        "other separators and spaces are the same key; comments are kept",
        PinVersion.withMarkers("# flutter.versionCode=3\n  flutter.versionCode : 56\nflutter.versionName 2.3.4\n")
            .equals("# flutter.versionCode=3\n" + code + "\n" + name + "\n"));
    expect(
        "a continued value goes with its line",
        PinVersion.withMarkers("flutter.versionName=2.3.\\\n  4\nsdk.dir=/sdk\nflutter.versionCode=5\n")
            .equals(name + "\nsdk.dir=/sdk\n" + code + "\n"));
    expect("a longer key is another key", PinVersion.withMarkers("flutter.versionCodeX=1\n").startsWith("flutter.versionCodeX=1\n" + code));
  }

  private static Properties load(Path file) throws IOException {
    Properties p = new Properties();
    try (java.io.InputStream in = Files.newInputStream(file)) {
      p.load(in);
    }
    return p;
  }

  private static Process child(String mode, Path file, Path ready) throws IOException {
    String java = ProcessHandle.current().info().command().orElse(Path.of(System.getProperty("java.home"), "bin", "java").toString());
    return new ProcessBuilder(java, "-cp", System.getProperty("java.class.path"), PinTest.class.getName(), mode, file.toString(), ready.toString())
        .redirectOutput(ProcessBuilder.Redirect.INHERIT)
        .redirectError(ProcessBuilder.Redirect.INHERIT)
        .start();
  }

  private static void await(Path ready) throws InterruptedException {
    for (int i = 0; i < 600 && !Files.exists(ready); i++) Thread.sleep(100);
    if (!Files.exists(ready)) throw new IllegalStateException("the child pin run did not start");
  }

  /** The run sees the markers, the file has its own bytes afterwards, after a killed run and with two runs at once. */
  private static void localProperties() throws Exception {
    Path dir = Files.createTempDirectory("pin_version");
    Path file = dir.resolve("local.properties");
    byte[] original = "sdk.dir=/opt/android-sdk\r\nflutter.sdk=/opt/flutter\r\nflutter.versionName=2.3.4\r\nflutter.versionCode=56\r\n".getBytes(StandardCharsets.ISO_8859_1);
    Files.write(file, original);
    Path backup = PinVersion.backupOf(file);

    try (PinVersion v = PinVersion.open(file)) {
      Properties p = load(file);
      expect("during the run: the code marker", "1073741823".equals(p.getProperty("flutter.versionCode")));
      expect("during the run: the name marker", "@pubspec.version@".equals(p.getProperty("flutter.versionName")));
      expect("during the run: the SDK is unchanged", "/opt/flutter".equals(p.getProperty("flutter.sdk")));
      expect("during the run: the backup holds the file", java.util.Arrays.equals(Files.readAllBytes(backup), original));
    }
    expect("after the run: the same bytes", java.util.Arrays.equals(Files.readAllBytes(file), original));
    expect("after the run: no backup", !Files.exists(backup));

    // A run that exits early (die calls System.exit) puts the file back in its shutdown hook.
    Path ready = dir.resolve("ready1");
    Process exits = child("--hold-exit", file, ready);
    expect("an early exit is an exit", exits.waitFor(60, TimeUnit.SECONDS) && exits.exitValue() == 1);
    expect("after an early exit: the same bytes", java.util.Arrays.equals(Files.readAllBytes(file), original));
    expect("after an early exit: no backup", !Files.exists(backup));

    // A killed run leaves the markers and the backup; the next run puts the file back first.
    ready = dir.resolve("ready2");
    Process killed = child("--hold", file, ready);
    await(ready);
    killed.destroyForcibly().waitFor();
    expect("a killed run leaves the backup", Files.exists(backup));
    expect("a killed run's backup is in android/.gradle", backup.getParent().getFileName().toString().equals(".gradle"));
    try (java.util.stream.Stream<Path> files = Files.list(dir)) {
      expect("a killed run leaves nothing beside the file", files.map(f -> f.getFileName().toString()).filter(n -> !n.startsWith("ready")).sorted().toList().equals(List.of(".gradle", "local.properties")));
    }
    expect("a killed run leaves the markers", "1073741823".equals(load(file).getProperty("flutter.versionCode")));
    try (PinVersion v = PinVersion.open(file)) {
      expect("after a killed run: the backup is the user's file", java.util.Arrays.equals(Files.readAllBytes(backup), original));
    }
    expect("after the run that follows a killed one: the same bytes", java.util.Arrays.equals(Files.readAllBytes(file), original));
    expect("after the run that follows a killed one: no backup", !Files.exists(backup));

    // Two runs at once: the second waits for the first, so it never takes the markers for the user's values.
    ready = dir.resolve("ready3");
    Process first = child("--hold", file, ready);
    await(ready);
    byte[][] seen = new byte[1][];
    Thread second = new Thread(() -> {
      try (PinVersion v = PinVersion.open(file)) {
        seen[0] = Files.readAllBytes(backup);
      } catch (IOException e) {
        throw new java.io.UncheckedIOException(e);
      }
    });
    second.start();
    second.join(1000);
    expect("the second run waits for the first", second.isAlive());
    Files.writeString(releaseOf(ready), "");
    expect("the first run ends", first.waitFor(60, TimeUnit.SECONDS) && first.exitValue() == 0);
    second.join(60000);
    expect("the second run's backup is the user's file", seen[0] != null && java.util.Arrays.equals(seen[0], original));
    expect("after two runs: the same bytes", java.util.Arrays.equals(Files.readAllBytes(file), original));
    expect("after two runs: no backup", !Files.exists(backup));
  }

  /** A killed run's backup is put back only over the bytes that run wrote: a file changed since stays. */
  private static void changedAfterKill() throws Exception {
    Path dir = Files.createTempDirectory("pin_version_changed");
    Path file = dir.resolve("local.properties");
    byte[] original = (SDK + "flutter.versionCode=56\n").getBytes(StandardCharsets.ISO_8859_1);
    Files.write(file, original);
    Path ready = dir.resolve("ready");
    Process killed = child("--hold", file, ready);
    await(ready);
    killed.destroyForcibly().waitFor();
    expect("a killed run leaves the hash of what it wrote", Files.exists(PinVersion.markedOf(file)));
    byte[] newer = (SDK + "flutter.versionName=2.4.0\nflutter.versionCode=57\n").getBytes(StandardCharsets.ISO_8859_1);
    Files.write(file, newer);
    try (PinVersion v = PinVersion.open(file)) {
      expect("a file changed after a killed run is the user's: it is backed up", java.util.Arrays.equals(Files.readAllBytes(PinVersion.backupOf(file)), newer));
    }
    expect("a file changed after a killed run keeps its bytes", java.util.Arrays.equals(Files.readAllBytes(file), newer));
    expect("no backup after that run", !Files.exists(PinVersion.backupOf(file)) && !Files.exists(PinVersion.markedOf(file)));

    // A backup without the hash (a run killed before it wrote the markers): the file was not changed.
    Files.write(PinVersion.backupOf(file), original);
    try (PinVersion v = PinVersion.open(file)) {
      expect("a backup without its hash is not put back", java.util.Arrays.equals(Files.readAllBytes(PinVersion.backupOf(file)), newer));
    }
    expect("a backup without its hash leaves the file", java.util.Arrays.equals(Files.readAllBytes(file), newer));
  }

  /** A read-only file fails before anything changes; a link stays a link and its target gets the bytes. */
  private static void readOnlyAndLinks() throws Exception {
    Path dir = Files.createTempDirectory("pin_version_ro");
    Path file = dir.resolve("local.properties");
    byte[] original = SDK.getBytes(StandardCharsets.ISO_8859_1);
    Files.write(file, original);
    expect("the file can be made read-only", file.toFile().setWritable(false));
    try {
      PinVersion.open(file).close();
      expect("a read-only file fails", false);
    } catch (IOException e) {
      expect("a read-only file is named as such", e.getMessage().contains("local.properties is read-only") && e.getMessage().contains("make it writable"));
    }
    file.toFile().setWritable(true);
    expect("a read-only file keeps its bytes", java.util.Arrays.equals(Files.readAllBytes(file), original));
    expect("a read-only file leaves no backup", !Files.exists(PinVersion.backupOf(file)) && !Files.exists(PinVersion.markedOf(file)));
    try (PinVersion v = PinVersion.open(file)) {
      expect("the lock is free after a read-only file", true);
    }

    Path target = Files.createDirectories(dir.resolve("elsewhere")).resolve("local.properties");
    Files.write(target, original);
    Path link = Files.createDirectories(dir.resolve("android")).resolve("local.properties");
    try {
      Files.createSymbolicLink(link, target);
    } catch (IOException | UnsupportedOperationException e) {
      System.out.println("skipped: no symbolic links here (" + e + ")");
      return;
    }
    try (PinVersion v = PinVersion.open(link)) {
      expect("through a link: the target has the markers", "1073741823".equals(load(target).getProperty("flutter.versionCode")));
      expect("through a link: the link stays a link", Files.isSymbolicLink(link));
    }
    expect("through a link: the target has its bytes back", java.util.Arrays.equals(Files.readAllBytes(target), original));
    Path ready = dir.resolve("ready");
    Process killed = child("--hold", link, ready);
    await(ready);
    killed.destroyForcibly().waitFor();
    PinVersion.open(link).close();
    expect("a link after a killed run stays a link", Files.isSymbolicLink(link));
    expect("its target after a killed run has its bytes back", java.util.Arrays.equals(Files.readAllBytes(target), original));
  }

  /** The file's inode, or null where there is none (Windows). */
  private static Object inode(Path file) {
    try {
      return Files.getAttribute(file, "unix:ino");
    } catch (IOException | UnsupportedOperationException | IllegalArgumentException e) {
      return null;
    }
  }

  /**
   * Every write of the file is a rename of a whole copy over it, so a kill cannot leave a part of it:
   * a new inode each time, the file's permissions kept, no copy left beside it, and a copy that a
   * killed write left is removed by the next run.
   */
  private static void atomicWrites() throws Exception {
    Path dir = Files.createTempDirectory("pin_version_atomic");
    Path file = dir.resolve("local.properties");
    byte[] original = SDK.getBytes(StandardCharsets.ISO_8859_1);
    Files.write(file, original);
    boolean posix = true;
    try {
      Files.setPosixFilePermissions(file, java.nio.file.attribute.PosixFilePermissions.fromString("rw-r-----"));
    } catch (UnsupportedOperationException e) {
      posix = false;
    }
    Object before = inode(file);
    Object during;
    try (PinVersion v = PinVersion.open(file)) {
      during = inode(file);
      expect("the markers are renamed into place", before == null || !before.equals(during));
      expect("no copy beside the file during the run", !Files.exists(PinVersion.partialOf(file)));
    }
    Object after = inode(file);
    expect("the file's bytes are renamed back into place", before == null || !during.equals(after));
    expect("after the run: the same bytes", java.util.Arrays.equals(Files.readAllBytes(file), original));
    expect("after the run: no copy beside the file", !Files.exists(PinVersion.partialOf(file)));
    if (posix) {
      expect("after the run: the file's permissions", java.nio.file.attribute.PosixFilePermissions.toString(Files.getPosixFilePermissions(file)).equals("rw-r-----"));
    }

    // A run killed while it wrote a copy: the copy goes, the file (whole) stays.
    Files.write(PinVersion.partialOf(file), "flutter.versionCode=10737".getBytes(StandardCharsets.ISO_8859_1));
    PinVersion.open(file).close();
    expect("a copy a killed write left is removed", !Files.exists(PinVersion.partialOf(file)));
    expect("a copy a killed write left does not change the file", java.util.Arrays.equals(Files.readAllBytes(file), original));

    // A killed run's backup is recovered atomically too. Hold an open fd on
    // the marked inode across recovery so POSIX filesystems cannot free and
    // immediately reuse that inode number on a later `replace(...)`.
    Path ready = dir.resolve("ready");
    Process killed = child("--hold", file, ready);
    await(ready);
    killed.destroyForcibly().waitFor();
    Object marked = inode(file);
    try (FileChannel held = marked != null ? FileChannel.open(file, StandardOpenOption.READ) : null) {
      PinVersion.open(file).close();
      expect("after a killed run: the backup is renamed into place", marked == null || !marked.equals(inode(file)));
      if (held != null) {
        ByteBuffer buf = ByteBuffer.allocate((int) held.size());
        while (buf.hasRemaining() && held.read(buf) >= 0) {}
        expect(
            "after a killed run: the unlinked inode keeps the markers",
            new String(buf.array(), StandardCharsets.ISO_8859_1).contains(PinVersion.CODE_MARKER));
      }
    }
    expect("after a killed run: the same bytes", java.util.Arrays.equals(Files.readAllBytes(file), original));
    expect(
        "after a killed run: no backup or copy left behind",
        !Files.exists(PinVersion.backupOf(file))
            && !Files.exists(PinVersion.markedOf(file))
            && !Files.exists(PinVersion.partialOf(file)));
  }

  /** The warning when the pin has a version code of its own and the app's Gradle file reads the key itself. */
  private static void warning() {
    String old = "def flutterVersionCode = localProperties.getProperty('flutter.versionCode')\n";
    String pinned = "{\n    \"version_code\": 56,\n}\n";
    String markers = "{\n    \"version_code\": 1073741823,\n}\n";
    String w = PinVersion.warning(pinned, old, "android/app/build.gradle");
    expect("a version code of its own with the key in quotes warns", w != null && w.contains("is 56") && w.contains("`versionCode = flutter.versionCode`") && w.contains("android/app/build.gradle"));
    expect("the markers do not warn", PinVersion.warning(markers, old, "android/app/build.gradle") == null);
    expect("a literal version code does not warn", PinVersion.warning(pinned, "versionCode = 56\n", "android/app/build.gradle.kts") == null);
    expect("the stock template does not warn", PinVersion.warning(pinned, "versionCode = flutter.versionCode\n", "android/app/build.gradle.kts") == null);
  }

  /** The file that lets a `--hold` child run end. */
  private static Path releaseOf(Path ready) {
    return ready.resolveSibling(ready.getFileName() + ".release");
  }

  /** A child pin run: `--hold` keeps the markers until its release file exists, `--hold-exit` exits as `die` does. */
  private static void hold(String mode, Path file, Path ready) throws IOException {
    PinVersion v = PinVersion.open(file);
    Files.writeString(ready, "");
    if (mode.equals("--hold-exit")) System.exit(1);
    // Not stdin: `destroyForcibly` closes the child's stdin right after it sends SIGKILL, and a child
    // woken by that end of input could start to put the file back before the signal lands.
    Path release = releaseOf(ready);
    try {
      while (!Files.exists(release)) Thread.sleep(50);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
    v.close();
  }

  /** `--check` ignores signing.name on non-debuggable variants, but still checks debuggable variants and scheme flags. */
  private static String pinWithVariants(
      String lockPackages, String debugSignName, String profileSignName, String releaseSignJson, String devReleaseSignJson) {
    return "{\n"
        + "    \"android_plugins\": [\"camera_android 0.10.9\"],\n"
        + "    \"inputs\": {\"android/build.gradle.kts\": \"00\"},\n"
        + (lockPackages == null ? "" : "    \"lock_packages\": [" + lockPackages + "],\n")
        + "    \"projects\": {\n"
        + "        \":app\": {\n"
        + "            \"type\": \"application\",\n"
        + "            \"variants\": {\n"
        + "                \"debug\": {\"debuggable\": true, \"signing\": {\"name\": \"" + debugSignName + "\"}},\n"
        + "                \"profile\": {\"debuggable\": true, \"signing\": {\"name\": \"" + profileSignName + "\"}},\n"
        + "                \"release\": {\"debuggable\": false, \"signing\": " + releaseSignJson + "},\n"
        + "                \"devRelease\": {\"debuggable\": false, \"signing\": " + devReleaseSignJson + "}\n"
        + "            }\n"
        + "        }\n"
        + "    },\n"
        + "    \"schema\": 4\n"
        + "}\n";
  }

  private static void checkSigningNameIgnoredForRelease() {
    String withoutKeyProps = pinWithVariants("\"meta 1.15.0\"", "debug", "debug", "{\"name\": \"debug\"}", "{\"name\": \"debug\"}");
    String withKeyProps = pinWithVariants("\"meta 1.16.0\"", "debug", "debug", "{\"name\": \"release\"}", "{\"name\": \"staging\"}");
    expect("release and flavored non-debuggable signing names are ignored by --check", Pin.sameForCheck(withoutKeyProps, withKeyProps));
    expect("debuggable debug signing name changes fail --check",
        !Pin.sameForCheck(withoutKeyProps, pinWithVariants("\"meta 1.15.0\"", "custom", "debug", "{\"name\": \"debug\"}", "{\"name\": \"debug\"}")));
    expect("debuggable profile signing name changes fail --check",
        !Pin.sameForCheck(withoutKeyProps, pinWithVariants("\"meta 1.15.0\"", "debug", "custom", "{\"name\": \"debug\"}", "{\"name\": \"debug\"}")));
    String releaseV1 = pinWithVariants("\"meta 1.15.0\"", "debug", "debug", "{\"name\": \"release\", \"v1\": false, \"v2\": true}", "{\"name\": \"debug\"}");
    String releaseV1Changed = pinWithVariants("\"meta 1.15.0\"", "debug", "debug", "{\"name\": \"debug\", \"v1\": true, \"v2\": true}", "{\"name\": \"debug\"}");
    expect("non-debuggable signing scheme changes still fail --check", !Pin.sameForCheck(releaseV1, releaseV1Changed));
    expect("invalid JSON returns false in sameForCheck", !Pin.sameForCheck(withoutKeyProps, "{not valid json"));
  }

  public static void main(String[] args) throws Exception {
    if (args.length == 3 && args[0].startsWith("--hold")) {
      hold(args[0], Path.of(args[1]), Path.of(args[2]));
      return;
    }
    String legacy = pin(null);
    String now = pin("\n        \"camera_android 0.10.9\",\n        \"meta 1.15.0\"\n    ");
    String bumped = pin("\n        \"camera_android 0.10.9\",\n        \"meta 1.16.0\"\n    ");
    String empty = pin("\n\n    ");
    expect("the list is left out", Pin.withoutLockPackages(now).equals(legacy));
    expect("a Dart-only change compares equal", Pin.withoutLockPackages(bumped).equals(Pin.withoutLockPackages(now)));
    expect("an empty list is left out", Pin.withoutLockPackages(empty).equals(legacy));
    expect("a pin without the list is unchanged", Pin.withoutLockPackages(legacy).equals(legacy));
    String last = "{\n    \"android_plugins\": [\n\n    ],\n    \"lock_packages\": [\n        \"meta 1.15.0\"\n    ]\n}\n";
    expect("the list as the last key is left out", Pin.withoutLockPackages(last).equals("{\n    \"android_plugins\": [\n\n    ]\n}\n"));
    expect(
        "other keys still differ",
        !Pin.withoutLockPackages(now).equals(Pin.withoutLockPackages(now.replace("\"00\"", "\"01\""))));
    checkSigningNameIgnoredForRelease();
    extraInits();
    markers();
    localProperties();
    changedAfterKill();
    readOnlyAndLinks();
    atomicWrites();
    warning();
    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
