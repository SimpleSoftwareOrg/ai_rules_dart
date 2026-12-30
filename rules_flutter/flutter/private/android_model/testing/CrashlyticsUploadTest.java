// Unit tests of `bazel run //:<app>_crashlytics_upload` (CrashlyticsUpload.java):
//   - fake `firebase` CLI argument verification (mapping upload and symbols upload)
//   - multiple ABIs staged into one temporary directory, ignoring non-`.symbols` files, cleaned up after
//   - paths with spaces (in FIREBASE_CLI, mapping, values.xml, .symbols, and staging dir)
//   - `--app` override and missing `google_app_id` error
//   - `--dry-run` prints commands without executing `firebase`, even when `firebase` is not on PATH
//   - missing mapping (R8 off) and missing symbols skipped cleanly with clear messages
//   - `FIREBASE_CLI` and `PATH` resolution on POSIX and Windows (`firebase.cmd`) and install help when missing
//   - Bazel runfiles manifest resolution including space-escaped entries
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

public final class CrashlyticsUploadTest {
  private static int failures = 0;

  private static void check(String what, boolean ok) {
    if (!ok) {
      System.err.println("FAIL: " + what);
      failures++;
    }
  }

  private static Path createFakeFirebase(Path dir, String name, Path logDir) throws Exception {
    Files.createDirectories(dir);
    Files.createDirectories(logDir);
    Path exe = dir.resolve(name);
    // Logs each invocation's args (null-byte or line-delimited) and copies staged symbol names if symbols:upload.
    String script = "#!/bin/sh\n"
        + "count_file=\"" + logDir + "/count\"\n"
        + "n=0\n"
        + "if [ -f \"$count_file\" ]; then n=$(cat \"$count_file\"); fi\n"
        + "n=$((n + 1))\n"
        + "echo \"$n\" > \"$count_file\"\n"
        + "args_file=\"" + logDir + "/call_${n}.args\"\n"
        + ": > \"$args_file\"\n"
        + "for a in \"$@\"; do printf '%s\\n' \"$a\" >> \"$args_file\"; done\n"
        + "if [ \"$1\" = \"crashlytics:symbols:upload\" ]; then\n"
        + "  ls -1 \"$3\" | sort > \"" + logDir + "/staged_${n}.txt\"\n"
        + "fi\n"
        + "if [ -f \"" + logDir + "/fail\" ]; then echo 'simulated firebase error' >&2; exit 2; fi\n"
        + "echo \"fake firebase ok: $1\"\n";
    Files.writeString(exe, script, StandardCharsets.UTF_8);
    exe.toFile().setExecutable(true);
    return exe;
  }

  private static void clearLog(Path logDir) throws Exception {
    CrashlyticsUpload.deleteRecursively(logDir);
    Files.createDirectories(logDir);
  }

  private static List<String> callArgs(Path logDir, int index) throws Exception {
    Path p = logDir.resolve("call_" + index + ".args");
    return Files.exists(p) ? Files.readAllLines(p, StandardCharsets.UTF_8) : List.of();
  }

  private static void testParseConfig() {
    String json = "{\"app_id\": \"1:123:android:abc\", "
        + "\"mapping\": \"_main/pkg/dir with space/mapping.txt\", "
        + "\"resource_file\": \"_main/pkg/values.xml\", "
        + "\"symbols\": [\"_main/pkg/app.android-arm.symbols\", \"_main/pkg/app.android-arm64.symbols\"]}";
    CrashlyticsUpload.Config c = CrashlyticsUpload.parseConfig(json);
    check("parse app_id", "1:123:android:abc".equals(c.appId));
    check("parse mapping with space", "_main/pkg/dir with space/mapping.txt".equals(c.mapping));
    check("parse resource_file", "_main/pkg/values.xml".equals(c.resourceFile));
    check("parse symbols", List.of("_main/pkg/app.android-arm.symbols", "_main/pkg/app.android-arm64.symbols").equals(c.symbols));

    CrashlyticsUpload.Config empty = CrashlyticsUpload.parseConfig("{\"app_id\": \"\", \"mapping\": null, \"resource_file\": null, \"symbols\": []}");
    check("parse null mapping", empty.mapping == null && empty.resourceFile == null && empty.symbols.isEmpty());
  }

  private static void testResolveFirebase(Path tmp) throws Exception {
    Path binPosix = Files.createDirectories(tmp.resolve("bin posix"));
    Path fbPosix = binPosix.resolve("firebase");
    Files.writeString(fbPosix, "#!/bin/sh\n", StandardCharsets.UTF_8);
    fbPosix.toFile().setExecutable(true);

    // POSIX PATH resolution with spaces in directory.
    String got = CrashlyticsUpload.resolveFirebase(Map.of("PATH", "/nonexistent:" + binPosix), false, false);
    check("POSIX PATH with space resolves firebase", fbPosix.toAbsolutePath().normalize().toString().equals(got));

    // Non-executable file on POSIX is skipped.
    if (CrashlyticsUpload.isWindows()) {
      System.out.println("skipped POSIX skips non-executable firebase: Windows has no POSIX executable bit");
    } else {
      Path binNoExec = Files.createDirectories(tmp.resolve("bin_noexec"));
      Files.writeString(binNoExec.resolve("firebase"), "not exec", StandardCharsets.UTF_8);
      String got2 = CrashlyticsUpload.resolveFirebase(Map.of("PATH", binNoExec + ":" + binPosix), false, false);
      check("POSIX skips non-executable firebase", fbPosix.toAbsolutePath().normalize().toString().equals(got2));
    }

    // Windows PATH resolution: prefers .cmd over extensionless POSIX shell script placed by npm.
    Path binWin = Files.createDirectories(tmp.resolve("win npm"));
    Files.writeString(binWin.resolve("firebase"), "#!/bin/sh\n", StandardCharsets.UTF_8);
    Path fbCmd = Files.writeString(binWin.resolve("firebase.cmd"), "@echo off\r\n", StandardCharsets.UTF_8);
    String gotWin = CrashlyticsUpload.resolveFirebase(Map.of("Path", "\"" + binWin + "\";C:\\missing"), false, true);
    check("Windows PATH resolves firebase.cmd", fbCmd.toAbsolutePath().normalize().toString().equals(gotWin));

    // Windows .bat and .exe fallback.
    Path binBat = Files.createDirectories(tmp.resolve("win_bat"));
    Path fbBat = Files.writeString(binBat.resolve("firebase.bat"), "@echo off\r\n", StandardCharsets.UTF_8);
    check("Windows PATH resolves firebase.bat",
        fbBat.toAbsolutePath().normalize().toString().equals(CrashlyticsUpload.resolveFirebase(Map.of("PATH", binBat.toString()), false, true)));

    // FIREBASE_CLI overrides PATH.
    Path explicit = Files.writeString(tmp.resolve("custom cli"), "#!/bin/sh\n", StandardCharsets.UTF_8);
    explicit.toFile().setExecutable(true);
    check("FIREBASE_CLI overrides PATH",
        explicit.toAbsolutePath().normalize().toString().equals(
            CrashlyticsUpload.resolveFirebase(Map.of("FIREBASE_CLI", explicit.toString(), "PATH", binPosix.toString()), false, false)));

    // Missing firebase fails with install instructions when not dry-run.
    String missingMsg = null;
    try {
      CrashlyticsUpload.resolveFirebase(Map.of("PATH", tmp.resolve("empty").toString()), false, false);
    } catch (CrashlyticsUpload.Fail f) {
      missingMsg = f.getMessage();
    }
    check("missing firebase fails", missingMsg != null);
    check("missing firebase gives npm install instructions",
        missingMsg != null && missingMsg.contains("npm install -g firebase-tools") && missingMsg.contains("FIREBASE_CLI"));

    // Missing firebase in dry-run falls back cleanly without failing.
    check("dry-run missing firebase POSIX fallback",
        "firebase".equals(CrashlyticsUpload.resolveFirebase(Map.of("PATH", ""), true, false)));
    check("dry-run missing firebase Windows fallback",
        "firebase.cmd".equals(CrashlyticsUpload.resolveFirebase(Map.of("PATH", ""), true, true)));
  }

  private static void testRunfileManifest(Path tmp) throws Exception {
    Path target = Files.writeString(tmp.resolve("file with space.txt"), "hello", StandardCharsets.UTF_8);
    Path manifest = tmp.resolve("MANIFEST");
    String escapedTarget = target.toString().replace("\\", "\\b").replace(" ", "\\s");
    Files.writeString(manifest, " _main/pkg/my\\sfile.txt " + escapedTarget + "\n_main/pkg/plain.txt " + target + "\n", StandardCharsets.UTF_8);
    Map<String, String> env = Map.of("RUNFILES_MANIFEST_FILE", manifest.toString());
    check("manifest resolves plain entry", target.equals(CrashlyticsUpload.resolveRunfile("_main/pkg/plain.txt", env)));
    check("manifest resolves space-escaped entry", target.equals(CrashlyticsUpload.resolveRunfile("_main/pkg/my file.txt", env)));
  }

  private static void testDryRunAndFakeFirebase(Path tmp) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("windows")) {
      return;
    }
    Path spaceDir = Files.createDirectories(tmp.resolve("dir with spaces"));
    Path mapping = Files.writeString(spaceDir.resolve("my mapping.txt"), "# R8\n", StandardCharsets.UTF_8);
    Path values = Files.writeString(spaceDir.resolve("values id.xml"), "<resources/>", StandardCharsets.UTF_8);
    Path symArm = Files.writeString(spaceDir.resolve("app.android-arm.symbols"), "arm", StandardCharsets.UTF_8);
    Path symArm64 = Files.writeString(spaceDir.resolve("app.android-arm64.symbols"), "arm64", StandardCharsets.UTF_8);
    Path symX64 = Files.writeString(spaceDir.resolve("app.android-x64.symbols"), "x64", StandardCharsets.UTF_8);
    Path obfMap = Files.writeString(spaceDir.resolve("app.android-arm.obfuscation_map.json"), "{}", StandardCharsets.UTF_8);
    Path stagingTmp = Files.createDirectories(spaceDir.resolve("staging tmp"));

    Path logDir = tmp.resolve("logs");
    Path fakeFb = createFakeFirebase(spaceDir.resolve("cli dir"), "firebase", logDir);

    CrashlyticsUpload.Config fullConfig = new CrashlyticsUpload.Config(
        "1:123456:android:abcdef",
        mapping.toString(),
        values.toString(),
        List.of(symArm.toString(), symArm64.toString(), symX64.toString(), obfMap.toString()));

    // 1. --dry-run without firebase installed: prints both commands, invokes nothing, cleans staging dir.
    clearLog(logDir);
    ByteArrayOutputStream outBuf = new ByteArrayOutputStream();
    ByteArrayOutputStream errBuf = new ByteArrayOutputStream();
    Map<String, String> noCliEnv = new HashMap<>();
    noCliEnv.put("PATH", "");
    noCliEnv.put("TEST_TMPDIR", stagingTmp.toString());
    int rc = CrashlyticsUpload.execute(
        fullConfig,
        new String[] {"--dry-run"},
        noCliEnv,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    String dryOut = outBuf.toString(StandardCharsets.UTF_8);
    check("dry-run exits 0", rc == 0);
    check("dry-run does not run firebase", !Files.exists(logDir.resolve("count")));
    check("dry-run prints mapping command",
        dryOut.contains("firebase crashlytics:mappingfile:upload --app=1:123456:android:abcdef")
            && dryOut.contains(values.toString())
            && dryOut.contains(mapping.toString()));
    check("dry-run prints symbols command",
        dryOut.contains("firebase crashlytics:symbols:upload --app=1:123456:android:abcdef"));
    check("dry-run cleans staging dir", Files.list(stagingTmp).count() == 0);

    // 2. Real execution with fake firebase (FIREBASE_CLI with spaces, files with spaces, multiple ABIs).
    clearLog(logDir);
    outBuf.reset();
    errBuf.reset();
    Map<String, String> cliEnv = Map.of("FIREBASE_CLI", fakeFb.toString(), "TEST_TMPDIR", stagingTmp.toString());
    rc = CrashlyticsUpload.execute(
        fullConfig,
        new String[] {},
        cliEnv,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    String runOut = outBuf.toString(StandardCharsets.UTF_8);
    check("fake firebase run exits 0", rc == 0);
    check("fake firebase invoked twice", "2\n".equals(Files.readString(logDir.resolve("count"))));
    check("printed command quotes paths with spaces", runOut.contains("'" + fakeFb + "'"));
    check("call 1 args match mappingfile:upload",
        List.of(
            "crashlytics:mappingfile:upload",
            "--app=1:123456:android:abcdef",
            "--resource-file=" + values,
            mapping.toString()).equals(callArgs(logDir, 1)));
    List<String> c2 = callArgs(logDir, 2);
    check("call 2 args match symbols:upload",
        c2.size() == 3
            && "crashlytics:symbols:upload".equals(c2.get(0))
            && "--app=1:123456:android:abcdef".equals(c2.get(1))
            && c2.get(2).startsWith(stagingTmp.toString()));
    List<String> staged = Files.readAllLines(logDir.resolve("staged_2.txt"), StandardCharsets.UTF_8);
    check("staging dir holds all 3 ABI .symbols and excludes obfuscation map",
        List.of("app.android-arm.symbols", "app.android-arm64.symbols", "app.android-x64.symbols").equals(staged));
    check("staging dir cleaned up after run", Files.list(stagingTmp).count() == 0);

    // 3. --app override via PATH lookup.
    clearLog(logDir);
    outBuf.reset();
    Map<String, String> pathEnv = Map.of("PATH", fakeFb.getParent().toString(), "TEST_TMPDIR", stagingTmp.toString());
    rc = CrashlyticsUpload.execute(
        fullConfig,
        new String[] {"--app", "1:999:android:override"},
        pathEnv,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    check("--app override exits 0", rc == 0);
    check("call 1 uses overridden app id", callArgs(logDir, 1).contains("--app=1:999:android:override"));
    check("call 2 uses overridden app id", callArgs(logDir, 2).contains("--app=1:999:android:override"));

    // 4. Missing mapping (R8 off): skips mapping cleanly, still uploads symbols.
    clearLog(logDir);
    outBuf.reset();
    CrashlyticsUpload.Config r8Off = new CrashlyticsUpload.Config(
        "1:123456:android:abcdef", null, null, List.of(symArm.toString(), symArm64.toString()));
    rc = CrashlyticsUpload.execute(
        r8Off,
        new String[] {},
        cliEnv,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    String r8OffOut = outBuf.toString(StandardCharsets.UTF_8);
    check("R8 off exits 0", rc == 0);
    check("R8 off prints skip message for mapping", r8OffOut.contains("skipping mapping file upload"));
    check("R8 off invokes firebase once (symbols only)", "1\n".equals(Files.readString(logDir.resolve("count"))));
    check("R8 off runs symbols:upload", "crashlytics:symbols:upload".equals(callArgs(logDir, 1).get(0)));

    // 5. Missing symbols: skips symbol upload cleanly, still uploads mapping.
    clearLog(logDir);
    outBuf.reset();
    CrashlyticsUpload.Config noSyms = new CrashlyticsUpload.Config(
        "1:123456:android:abcdef", mapping.toString(), values.toString(), List.of());
    rc = CrashlyticsUpload.execute(
        noSyms,
        new String[] {},
        cliEnv,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    String noSymsOut = outBuf.toString(StandardCharsets.UTF_8);
    check("no symbols exits 0", rc == 0);
    check("no symbols prints skip message", noSymsOut.contains("skipping symbol upload"));
    check("no symbols invokes firebase once (mapping only)", "1\n".equals(Files.readString(logDir.resolve("count"))));
    check("no symbols runs mappingfile:upload", "crashlytics:mappingfile:upload".equals(callArgs(logDir, 1).get(0)));

    // 6. Both mapping and symbols missing: skips both cleanly without needing firebase.
    clearLog(logDir);
    outBuf.reset();
    CrashlyticsUpload.Config neither = new CrashlyticsUpload.Config("1:123456:android:abcdef", null, null, List.of());
    rc = CrashlyticsUpload.execute(
        neither,
        new String[] {},
        noCliEnv,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    String neitherOut = outBuf.toString(StandardCharsets.UTF_8);
    check("neither exits 0 without firebase", rc == 0);
    check("neither skips both", neitherOut.contains("skipping mapping file upload") && neitherOut.contains("skipping symbol upload"));

    // 7. Missing google_app_id without --app fails clearly.
    CrashlyticsUpload.Config noAppId = new CrashlyticsUpload.Config("", mapping.toString(), values.toString(), List.of());
    String noAppMsg = null;
    try {
      CrashlyticsUpload.execute(noAppId, new String[] {"--dry-run"}, noCliEnv, new PrintStream(outBuf), new PrintStream(errBuf), false);
    } catch (CrashlyticsUpload.Fail f) {
      noAppMsg = f.getMessage();
    }
    check("missing app id fails naming --app", noAppMsg != null && noAppMsg.contains("--app"));

    // 8. Failing firebase process propagates failure and cleans staging dir.
    clearLog(logDir);
    Files.writeString(logDir.resolve("fail"), "1", StandardCharsets.UTF_8);
    String failMsg = null;
    try {
      CrashlyticsUpload.execute(fullConfig, new String[] {}, cliEnv, new PrintStream(outBuf), new PrintStream(errBuf), false);
    } catch (CrashlyticsUpload.Fail f) {
      failMsg = f.getMessage();
    }
    check("nonzero firebase exit throws Fail", failMsg != null && failMsg.contains("exited with code 2"));
    check("staging dir cleaned on failure", Files.list(stagingTmp).count() == 0);
  }

  private static void testConfigFlagAndRunMain(Path tmp) throws Exception {
    Path runfiles = Files.createDirectories(tmp.resolve("cfg_runfiles"));
    Path cfgPrimary = Files.createDirectories(runfiles.resolve("_main/app")).resolve("primary.json");
    Files.writeString(
        cfgPrimary,
        "{\"app_id\":\"1:111:android:aaa\",\"mapping\":\"\",\"resource_file\":\"\",\"symbols\":[]}",
        StandardCharsets.UTF_8);
    Path cfgProp = Files.createDirectories(runfiles.resolve("_main/app")).resolve("prop.json");
    Files.writeString(
        cfgProp,
        "{\"app_id\":\"1:222:android:bbb\",\"mapping\":\"\",\"resource_file\":\"\",\"symbols\":[]}",
        StandardCharsets.UTF_8);
    Map<String, String> env = Map.of("RUNFILES_DIR", runfiles.toString());

    // 1. `--config <rlocation>` works without system property and forwards remaining args.
    ByteArrayOutputStream outBuf = new ByteArrayOutputStream();
    ByteArrayOutputStream errBuf = new ByteArrayOutputStream();
    int rc = CrashlyticsUpload.runMain(
        new String[] {"--config", "_main/app/primary.json", "--dry-run"},
        null,
        env,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    check("--config <rlocation> exits 0", rc == 0);

    // 2. `--config=<path>` overrides `-Drules_flutter.crashlytics_upload` property.
    Path mapping = tmp.resolve("cfg_override_mapping.txt");
    Files.writeString(mapping, "a -> b\n", StandardCharsets.UTF_8);
    Path values = tmp.resolve("cfg_override_values.xml");
    Files.writeString(values, "<resources/>", StandardCharsets.UTF_8);
    Path cfgOverride = tmp.resolve("override.json");
    Files.writeString(
        cfgOverride,
        "{\"app_id\":\"1:333:android:ccc\",\"mapping\":"
            + jsonQuote(mapping.toString())
            + ",\"resource_file\":"
            + jsonQuote(values.toString())
            + ",\"symbols\":[]}",
        StandardCharsets.UTF_8);
    outBuf.reset();
    rc = CrashlyticsUpload.runMain(
        new String[] {"--config=" + cfgOverride, "--dry-run"},
        "app/prop.json",
        env,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    String overrideOut = outBuf.toString(StandardCharsets.UTF_8);
    check("--config= overrides property exits 0", rc == 0);
    check("--config= manifest app_id wins over property", overrideOut.contains("--app=1:333:android:ccc"));

    // 3. Fallback to `-Drules_flutter.crashlytics_upload` property when `--config` is absent.
    outBuf.reset();
    rc = CrashlyticsUpload.runMain(
        new String[] {"--dry-run"},
        "app/prop.json",
        env,
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8),
        false);
    check("property fallback exits 0", rc == 0);

    // 4. Error cases: missing both, dangling `--config`, empty `--config=`, nonexistent manifest.
    for (String[] bad : new String[][] {
          {"missing both", ""},
          {"dangling --config", "--config"},
          {"empty --config=", "--config="},
        }) {
      String msg = null;
      try {
        String[] callArgs = bad[1].isEmpty() ? new String[] {} : new String[] {bad[1]};
        CrashlyticsUpload.extractConfigArg(callArgs, null);
      } catch (CrashlyticsUpload.Fail f) {
        msg = f.getMessage();
      }
      check(bad[0] + " throws Fail naming --config", msg != null && msg.contains("--config"));
    }

    String missingFileMsg = null;
    try {
      CrashlyticsUpload.runMain(
          new String[] {"--config", "_main/app/does_not_exist.json"},
          null,
          env,
          new PrintStream(outBuf, true, StandardCharsets.UTF_8),
          new PrintStream(errBuf, true, StandardCharsets.UTF_8),
          false);
    } catch (CrashlyticsUpload.Fail f) {
      missingFileMsg = f.getMessage();
    }
    check(
        "missing manifest throws Fail",
        missingFileMsg != null && missingFileMsg.contains("cannot find upload manifest"));
  }

  private static String jsonQuote(String s) {
    return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
  }

  public static void main(String[] args) throws Exception {
    Path tmp = Files.createTempDirectory("rdf-crashlytics-upload-test");
    try {
      testParseConfig();
      testResolveFirebase(tmp);
      testRunfileManifest(tmp);
      testDryRunAndFakeFirebase(tmp);
      testConfigFlagAndRunMain(tmp);
    } finally {
      CrashlyticsUpload.deleteRecursively(tmp);
    }
    if (failures > 0) {
      System.err.println(failures + " failure(s)");
      System.exit(1);
    }
    System.out.println("crashlytics_upload_test: all passed");
  }
}
