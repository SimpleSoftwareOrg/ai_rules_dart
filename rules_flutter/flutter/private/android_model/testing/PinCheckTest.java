// The stale-pin check (see PinCheck.java), checked on any host: which differences between the pin and
// the build's plugin list fail the build, and whether the message says what fixes them.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;

public final class PinCheckTest {
  private static final String PIN = "bazel run //:android_pin";
  private static int failures = 0;
  private static Path dir;
  private static int runs = 0;

  private static final class Result {
    final int code;
    final String err;
    final boolean stamped;

    Result(int code, String err, boolean stamped) {
      this.code = code;
      this.err = err;
      this.stamped = stamped;
    }
  }

  private static Result check(List<String> pinned, List<String> list, List<String> inputs) throws Exception {
    return check(pinned, null, list, inputs);
  }

  /** `pinPackages`: the pin's `lock_packages`, or null for a pin written before it recorded them. */
  private static Result check(List<String> pinned, List<String> pinPackages, List<String> list, List<String> inputs)
      throws Exception {
    Path run = Files.createDirectories(dir.resolve("run" + runs++));
    Path out = run.resolve("stamp");
    List<String> args = new ArrayList<>(List.of("--out", out.toString(), "--pin", PIN, "--model", "//:android_model.json"));
    // `?<spec>`: an optional input (a file Gradle reads only when it exists); `dir:<dir>=<sha256>` a
    // directory's list of files as the pin has it, `jars:<dir>=<sha256>` its list of .jar and .aar
    // files, `ls:<path>` a file there now.
    for (String input : inputs) {
      if (input.startsWith("?")) args.addAll(List.of("--optional-input", input.substring(1)));
      else if (input.startsWith("dir:")) args.addAll(List.of("--input-dir", input.substring(4)));
      else if (input.startsWith("jars:")) args.addAll(List.of("--jar-dir", input.substring(5)));
      else if (input.startsWith("ls:")) args.addAll(List.of("--input-dir-file", input.substring(3)));
      else args.addAll(List.of("--input", input));
    }
    if (list != null) {
      Path file = run.resolve("app.android_plugins");
      Files.write(file, list);
      args.addAll(List.of("--plugin-list", file.toString()));
      for (String p : pinned) args.addAll(List.of("--plugin", p));
      if (pinPackages != null) {
        args.add("--pin-records-packages");
        for (String p : pinPackages) args.addAll(List.of("--pin-package", p));
      }
    }
    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    int code = PinCheck.run(args, new PrintStream(buf, true, StandardCharsets.UTF_8));
    return new Result(code, buf.toString(StandardCharsets.UTF_8), Files.isRegularFile(out));
  }

  private static Result check(List<String> pinned, List<String> list) throws Exception {
    return check(pinned, list, List.of());
  }

  private static void expect(String name, boolean ok, String detail) {
    if (!ok) {
      System.err.println("FAIL: " + name + "\n" + detail);
      failures++;
    }
  }

  private static void passes(String name, Result r) {
    expect(name, r.code == 0 && r.stamped && r.err.isEmpty(), "exit " + r.code + ", stderr:\n" + r.err);
  }

  private static void fails(String name, Result r, String... lines) {
    boolean ok = r.code == 1 && !r.stamped;
    String stderr = r.err.replace("\r\n", "\n");
    for (String line : lines) ok &= stderr.contains(line);
    expect(name, ok, "exit " + r.code + ", wanted every one of " + List.of(lines) + " in stderr:\n" + r.err);
  }

  private static String sha256(byte[] bytes) throws Exception {
    return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
  }

  public static void main(String[] args) throws Exception {
    String tmp = System.getenv("TEST_TMPDIR");
    dir = tmp != null ? Files.createTempDirectory(Path.of(tmp), "pincheck") : Files.createTempDirectory("pincheck");

    List<String> pin = List.of("camera_android 0.10.9", "url_launcher_android 6.3.35");
    List<String> lock = List.of(
        "complete",
        "camera_android 0.10.9",
        "url_launcher_android 6.3.35",
        "=camera_android 0.10.9",
        "=meta 1.15.0",
        "=url_launcher_android 6.3.35");
    passes("the build's plugins are the pin's", check(pin, lock));

    // A Gradle file the pin was computed from, unchanged, changed and gone.
    Path gradle = dir.resolve("build.gradle.kts");
    Files.writeString(gradle, "plugins {}\n");
    String sum = sha256(Files.readAllBytes(gradle));
    passes("an unchanged input", check(pin, lock, List.of("android/app/build.gradle.kts=" + sum + "=" + gradle)));
    fails(
        "a changed input",
        check(pin, lock, List.of("android/app/build.gradle.kts=" + "0".repeat(64) + "=" + gradle)),
        "is stale: it was written by Gradle for other contents of",
        "  android/app/build.gradle.kts",
        "Pin again and commit the result:",
        "  " + PIN,
        "See https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#keep-the-pin-fresh");
    fails("a removed input", check(pin, lock, List.of("android/settings.gradle.kts=" + sum + "=")), "  android/settings.gradle.kts (removed)");

    // The google-services.json files Gradle looks for: each with its hash, or `absent` where the pin
    // found none. A glob gives the check a file that appeared since.
    Path services = dir.resolve("google-services.json");
    Files.writeString(services, "{\"project_info\": {\"project_id\": \"dev\"}}\n");
    String servicesSum = sha256(Files.readAllBytes(services));
    passes(
        "optional inputs as the pin found them",
        check(pin, lock, List.of(
            "android/app/build.gradle.kts=" + sum + "=" + gradle,
            "?android/app/src/dev/google-services.json=" + servicesSum + "=" + services,
            "?android/app/src/prod/google-services.json=absent=")));
    fails(
        "a file Gradle would read that the pin found absent",
        check(pin, lock, List.of(
            "android/app/build.gradle.kts=" + sum + "=" + gradle,
            "?android/app/src/prod/google-services.json=absent=" + services)),
        "is stale: it was written by Gradle for other contents of",
        "  android/app/src/prod/google-services.json (added)",
        "  " + PIN);
    fails(
        "a changed optional input",
        check(pin, lock, List.of("?android/app/src/dev/google-services.json=" + "0".repeat(64) + "=" + services)),
        "  android/app/src/dev/google-services.json\n");
    fails(
        "a removed optional input",
        check(pin, lock, List.of("?android/app/src/dev/google-services.json=" + servicesSum + "=")),
        "  android/app/src/dev/google-services.json (removed)");
    // A directory of build logic (buildSrc): its list of files, sorted, a path a line.
    String listing = sha256("src/main/java/A.java\nsrc/main/kotlin/B.kt\n".getBytes(StandardCharsets.UTF_8));
    passes(
        "a directory with the files the pin listed",
        check(pin, lock, List.of(
            "dir:android/buildSrc=" + listing,
            "ls:android/buildSrc/src/main/kotlin/B.kt",
            "ls:android/buildSrc/src/main/java/A.java",
            "ls:android/buildSrcOther/C.kt")));
    fails(
        "a file added to a directory",
        check(pin, lock, List.of(
            "dir:android/buildSrc=" + listing,
            "ls:android/buildSrc/src/main/java/A.java",
            "ls:android/buildSrc/src/main/java/Added.java",
            "ls:android/buildSrc/src/main/kotlin/B.kt")),
        "  android/buildSrc/ (files added or removed)",
        "  " + PIN);
    fails(
        "a file removed from a directory",
        check(pin, lock, List.of("dir:android/buildSrc=" + listing, "ls:android/buildSrc/src/main/java/A.java")),
        "  android/buildSrc/ (files added or removed)");

    // Directories a `fileTree` takes libraries from. One lies in another and in one of build logic, and
    // each lists what is its own: only libraries, also below `bin` and `out`, not below `build`.
    String jars = sha256("libs/a.jar\nlibs/bin/b.aar\n".getBytes(StandardCharsets.UTF_8));
    String inner = sha256("a.jar\nbin/b.aar\n".getBytes(StandardCharsets.UTF_8));
    String logic = sha256("Main.kt\nlibs/a.jar\n".getBytes(StandardCharsets.UTF_8));
    List<String> nested = List.of("jars:android/app=" + jars, "jars:android/app/libs=" + inner, "dir:android/app=" + logic,
        "ls:android/app/Main.kt", "ls:android/app/libs/a.jar", "ls:android/app/libs/a.jar", "ls:android/app/libs/bin/b.aar",
        "ls:android/app/build/c.jar", "ls:android/app/.idea/d.jar");
    passes("directories of libraries, one in another", check(pin, lock, nested));
    List<String> more = new ArrayList<>(nested);
    more.add("ls:android/app/libs/out/e.jar");
    fails(
        "a library added to a directory",
        check(pin, lock, more),
        "  android/app/ (.jar or .aar files added or removed)",
        "  android/app/libs/ (.jar or .aar files added or removed)");

    // Two files of the same content, one for debug and one for release: each is compared.
    fails(
        "one of two equal files removed",
        check(pin, lock, List.of("android/app/debug/a.jar=" + sum + "=" + gradle, "android/app/release/a.jar=" + sum + "=")),
        "  android/app/release/a.jar (removed)");

    // Separate --input-path / --input-sha / --input-file flags preserve `=` inside file paths.
    {
      Path eqJar = dir.resolve("a=b.jar");
      Files.writeString(eqJar, "jar");
      String eqSum = sha256(Files.readAllBytes(eqJar));
      Path eqOut = Files.createDirectories(dir.resolve("run" + runs++)).resolve("stamp");
      ByteArrayOutputStream eqBuf = new ByteArrayOutputStream();
      int eqOk = PinCheck.run(
          List.of(
              "--out", eqOut.toString(), "--pin", PIN, "--model", "//:android_model.json",
              "--input-path=" + "android/app/eqdir/a=b.jar",
              "--input-sha=" + eqSum,
              "--input-file=" + eqJar),
          new PrintStream(eqBuf, true, StandardCharsets.UTF_8));
      passes("an unchanged input path containing '='", new Result(eqOk, eqBuf.toString(StandardCharsets.UTF_8), Files.isRegularFile(eqOut)));

      Path eqOut2 = Files.createDirectories(dir.resolve("run" + runs++)).resolve("stamp");
      ByteArrayOutputStream eqBuf2 = new ByteArrayOutputStream();
      int eqGone = PinCheck.run(
          List.of(
              "--out", eqOut2.toString(), "--pin", PIN, "--model", "//:android_model.json",
              "--input-path=" + "android/app/eqdir/a=b.jar",
              "--input-sha=" + eqSum,
              "--input-file="),
          new PrintStream(eqBuf2, true, StandardCharsets.UTF_8));
      fails(
          "a removed input path containing '='",
          new Result(eqGone, eqBuf2.toString(StandardCharsets.UTF_8), Files.isRegularFile(eqOut2)),
          "  android/app/eqdir/a=b.jar (removed)");
    }

    // A pin written before the rules recorded optional inputs has none: nothing to compare.
    passes("no optional inputs", check(pin, lock, List.of("android/app/build.gradle.kts=" + sum + "=" + gradle)));

    // The plugins of the lock against the pin's.
    fails(
        "a plugin at another version",
        check(pin, List.of("complete", "camera_android 0.10.9", "url_launcher_android 6.3.36", "=camera_android 0.10.9", "=url_launcher_android 6.3.36")),
        "pubspec.lock has other plugins with an Android side",
        "  url_launcher_android 6.3.36 (the pin has 6.3.35)",
        "  " + PIN);
    fails(
        "a plugin the pin does not have",
        check(pin, List.of("complete", "camera_android 0.10.9", "path_provider_android 2.2.0", "url_launcher_android 6.3.35")),
        "  path_provider_android 2.2.0 (not in the pin)");
    fails(
        "a plugin the lock no longer has",
        check(pin, List.of("complete", "camera_android 0.10.9", "=camera_android 0.10.9", "=meta 1.15.0")),
        "  url_launcher_android 6.3.35 (in the pin, no longer in pubspec.lock)",
        "Pin again and commit the result:");
    passes("a plugin of a package the list does not cover", check(pin, List.of("complete", "camera_android 0.10.9", "~url_launcher_android")));
    passes("a pinned plugin a partial list leaves out", check(pin, List.of("partial", "camera_android ")));
    passes("a package whose target states no version", check(List.of("local_plugin "), List.of("complete", "local_plugin ", "=local_plugin ")));

    // The lock holds the plugin at the pinned version, but its Bazel target declares no Android side
    // (an overlay that leaves it out): pinning again cannot drop what Gradle reads from the pubspec,
    // so the message says what can.
    Result unseen = check(pin, List.of("complete", "camera_android 0.10.9", "=camera_android 0.10.9", "=url_launcher_android 6.3.35"));
    fails(
        "a plugin whose target declares no Android side",
        unseen,
        "has plugins with an Android side whose Bazel targets declare none:",
        "  url_launcher_android 6.3.35",
        "give its flutter_plugin the pubspec's `android` platform");
    expect("that plugin is not called stale", !unseen.err.contains("is stale"), unseen.err);
    fails(
        "a plugin whose target declares no Android side, at another version",
        check(pin, List.of("complete", "camera_android 0.10.9", "=camera_android 0.10.9", "=url_launcher_android 6.3.36")),
        "  url_launcher_android 6.3.36 (the pin has 6.3.35)");

    // The reverse: a Bazel target declares an Android side (an overlay adds one) that Gradle did not
    // see. With the lock's packages in the pin, the check tells it from a pin that predates the plugin.
    List<String> pinPackages = List.of("camera_android 0.10.9", "meta 1.15.0", "sqlite3 2.4.0", "url_launcher_android 6.3.35");
    List<String> overlaid = List.of(
        "complete",
        "camera_android 0.10.9",
        "sqlite3 2.4.0",
        "url_launcher_android 6.3.35",
        "=camera_android 0.10.9",
        "=meta 1.15.0",
        "=sqlite3 2.4.0",
        "=url_launcher_android 6.3.35");
    Result adds = check(pin, pinPackages, overlaid, List.of());
    fails(
        "an overlay that adds an Android side Gradle did not see",
        adds,
        "has no Android side for plugins whose Bazel targets declare one:",
        "  sqlite3 2.4.0",
        "take `android` out of its",
        "  " + PIN);
    expect("that plugin is not called stale", !adds.err.contains("is stale") && !adds.err.contains("not in the pin"), adds.err);
    fails(
        "a plugin at a version the pin did not see",
        check(pin, pinPackages, List.of("complete", "camera_android 0.10.9", "sqlite3 2.5.0", "url_launcher_android 6.3.35", "=sqlite3 2.5.0"), List.of()),
        "  sqlite3 2.5.0 (not in the pin)",
        "Pin again and commit the result:");
    fails(
        "a plugin whose package the pin did not see",
        check(pin, pinPackages, List.of("complete", "camera_android 0.10.9", "path_provider_android 2.2.0", "url_launcher_android 6.3.35"), List.of()),
        "  path_provider_android 2.2.0 (not in the pin)");
    fails(
        "a pin written before it recorded the lock's packages",
        check(pin, null, overlaid, List.of()),
        "  sqlite3 2.4.0 (not in the pin)",
        "Pin again and commit the result:");
    passes("the build's plugins are the pin's, with the lock's packages recorded", check(pin, pinPackages, lock, List.of()));

    // Git plugins record `<name> <version> <resolved-ref>`: same version with another commit fails
    // as stale, same commit passes, and pins or lock targets without `git_refs` remain compatible.
    String refA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    String refB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
    List<String> gitPin = List.of("camera_android 0.10.9", "git_plugin 1.0.0 " + refA);
    passes(
        "a git plugin at the pinned version and resolved-ref",
        check(
            gitPin,
            List.of(
                "complete",
                "camera_android 0.10.9",
                "git_plugin 1.0.0 " + refA,
                "=camera_android 0.10.9",
                "=git_plugin 1.0.0 " + refA)));
    fails(
        "a git plugin at the same version but another resolved-ref",
        check(
            gitPin,
            List.of(
                "complete",
                "camera_android 0.10.9",
                "git_plugin 1.0.0 " + refB,
                "=camera_android 0.10.9",
                "=git_plugin 1.0.0 " + refB)),
        "pubspec.lock has other plugins with an Android side than it was written for",
        "  git_plugin 1.0.0 " + refB + " (the pin has 1.0.0 " + refA + ")",
        "  " + PIN);
    passes(
        "backwards compatible when lock target has no git_refs",
        check(
            gitPin,
            List.of(
                "complete",
                "camera_android 0.10.9",
                "git_plugin 1.0.0",
                "=camera_android 0.10.9",
                "=git_plugin 1.0.0")));
    passes(
        "backwards compatible when pin predates git_refs on a plugin",
        check(
            List.of("camera_android 0.10.9", "git_plugin 1.0.0"),
            List.of(
                "complete",
                "camera_android 0.10.9",
                "git_plugin 1.0.0 " + refA,
                "=camera_android 0.10.9",
                "=git_plugin 1.0.0 " + refA)));
    fails(
        "a git plugin whose target drops Android AND whose resolved-ref changed is stale",
        check(
            gitPin,
            List.of(
                "complete",
                "camera_android 0.10.9",
                "=camera_android 0.10.9",
                "=git_plugin 1.0.0 " + refB)),
        "  git_plugin 1.0.0 " + refB + " (the pin has 1.0.0 " + refA + ")");
    fails(
        "a git package whose overlay adds Android AND whose resolved-ref changed is stale",
        check(
            List.of("camera_android 0.10.9"),
            List.of("camera_android 0.10.9", "git_plugin 1.0.0 " + refA),
            List.of(
                "complete",
                "camera_android 0.10.9",
                "git_plugin 1.0.0 " + refB,
                "=camera_android 0.10.9",
                "=git_plugin 1.0.0 " + refB),
            List.of()),
        "  git_plugin 1.0.0 " + refB + " (not in the pin)",
        "Pin again and commit the result:");

    passes("an app that names no lock", check(pin, null));
    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
