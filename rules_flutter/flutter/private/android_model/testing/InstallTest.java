// `bazel run //:app_install` (Install.java) against a fake `adb` and fake `bundletool`, checked on
// every host with a Unix shell:
// - debug split-APK caching (size, mtime, ctime, inode, damaged state, device lost app)
// - key resolution (`ANDROID_KEYSTORE_*`, `android/key.properties`, `--key-properties`, `--debug-key`,
//   and missing-key error naming all three)
// - release APK signing into a temporary folder and guaranteed cleanup (both success and failure)
// - `split_per_abi` ABI selection via `ro.product.cpu.abilist`
// - `--from-bundle` (`build-apks --connected-device` and `install-apks`) with passwords only in temp files
// - `-s <serial>`, `--no-launch`, signature mismatch (#407), and unauthorized device handling.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.FileTime;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;

public final class InstallTest {
  private static int failures = 0;
  private static Path dir;
  private static Path sdk;
  private static Path fake;
  private static Path keystore;
  private static String storePassword;
  private static String keyAlias = "rdfinstalltest";

  private static void check(String what, boolean ok) {
    if (!ok) {
      System.err.println("FAIL: " + what);
      failures++;
    }
  }

  private static void write(Path p, String text) throws Exception {
    if (p.getParent() != null) Files.createDirectories(p.getParent());
    Files.writeString(p, text);
  }

  private static String log() throws Exception {
    Path l = fake.resolve("log");
    return Files.exists(l) ? Files.readString(l) : "";
  }

  private static void setUpKeystore() throws Exception {
    byte[] b = new byte[16];
    new SecureRandom().nextBytes(b);
    storePassword = "pw-" + HexFormat.of().formatHex(b);
    keystore = dir.resolve("keys/release.p12");
    Files.createDirectories(keystore.getParent());
    String keytool = Paths.get(System.getProperty("java.home"), "bin", "keytool").toString();
    ProcessBuilder pb = new ProcessBuilder(
        keytool, "-genkeypair",
        "-keystore", keystore.toString(),
        "-storetype", "PKCS12",
        "-storepass:env", "RDF_TEST_KS_PASS",
        "-alias", keyAlias,
        "-keyalg", "RSA",
        "-keysize", "2048",
        "-validity", "2",
        "-dname", "CN=rules_flutter install test")
        .redirectErrorStream(true);
    pb.environment().put("RDF_TEST_KS_PASS", storePassword);
    Process p = pb.start();
    String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    if (p.waitFor() != 0) throw new AssertionError("keytool failed:\n" + out);
  }

  private static void setUpFake() throws Exception {
    fake = dir.resolve("device");
    sdk = dir.resolve("sdk");
    Files.createDirectories(fake.resolve("bin"));
    Files.createDirectories(fake.resolve("tmp"));
    Files.createDirectories(sdk.resolve("platform-tools"));
    String f = fake.toString();
    Path adb = sdk.resolve("platform-tools/adb");
    write(adb, "#!/bin/sh\n"
        + "serial=''\n"
        + "if [ \"$1\" = -s ]; then serial=\"$2\"; shift 2; fi\n"
        + "if [ -e " + f + "/unauthorized ]; then echo 'error: device unauthorized.' >&2; exit 1; fi\n"
        + "cmd=$1; shift\n"
        + "case \"$cmd\" in\n"
        + "  shell)\n"
        + "    if [ -n \"$serial\" ]; then echo \"adb-serial=$serial\" >> " + f + "/log; fi\n"
        + "    c=$(printf '%s' \"$1\" | sed \"s#/data/local/tmp#" + f + "/tmp#g\")\n"
        + "    PATH=\"" + f + "/bin:$PATH\" sh -c \"$c\" ;;\n"
        + "  install-multiple)\n"
        + "    [ -e " + f + "/other-key ] && { echo 'Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: Existing package dev.t.app signatures do not match newer version; ignoring!]'; exit 1; }\n"
        + "    echo \"install-multiple${serial:+ -s $serial} $*\" >> " + f + "/log; touch " + f + "/installed ;;\n"
        + "  *) echo \"unexpected adb $cmd\" >&2; exit 2 ;;\n"
        + "esac\n");
    adb.toFile().setExecutable(true);
    write(fake.resolve("bin/pm"), "#!/bin/sh\n[ -e " + f + "/installed ] && echo package:/data/app/x/base.apk || exit 1\n");
    write(fake.resolve("bin/am"), "#!/bin/sh\necho \"am $*\" >> " + f + "/log\n");
    write(fake.resolve("bin/monkey"), "#!/bin/sh\necho \"monkey $*\" >> " + f + "/log\n");
    write(fake.resolve("bin/getprop"), "#!/bin/sh\n"
        + "if [ \"$1\" = ro.product.cpu.abilist ] && [ -e " + f + "/abilist ]; then cat " + f + "/abilist; exit 0; fi\n"
        + "if [ \"$1\" = ro.product.cpu.abi ] && [ -e " + f + "/abi ]; then cat " + f + "/abi; exit 0; fi\n"
        + "echo arm64-v8a,armeabi-v7a\n");
    for (String n : List.of("pm", "am", "monkey", "getprop")) fake.resolve("bin/" + n).toFile().setExecutable(true);

    Path fakeBt = fake.resolve("bin/fake-bundletool");
    write(fakeBt, "#!/bin/sh\n"
        + "sub=$1\n"
        + "echo \"bt:$*\" >> " + f + "/bt-argv\n"
        + "if [ \"$sub\" = build-apks ]; then\n"
        + "  ksp=''\n"
        + "  keyp=''\n"
        + "  for a in \"$@\"; do\n"
        + "    case \"$a\" in\n"
        + "      --output=*) out=${a#--output=} ;;\n"
        + "      --ks-pass=file:*) ksp=$(cat \"${a#--ks-pass=file:}\") ;;\n"
        + "      --key-pass=file:*) keyp=$(cat \"${a#--key-pass=file:}\") ;;\n"
        + "    esac\n"
        + "  done\n"
        + "  echo \"bt-pass:ks=$ksp;key=$keyp\" >> " + f + "/bt-pass\n"
        + "  echo apks-data > \"$out\"\n"
        + "  exit 0\n"
        + "fi\n"
        + "if [ \"$sub\" = install-apks ]; then\n"
        + "  [ -e " + f + "/bt-other-key ] && { echo 'INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match' >&2; exit 1; }\n"
        + "  touch " + f + "/installed\n"
        + "  exit 0\n"
        + "fi\n"
        + "echo \"unexpected bundletool $sub\" >&2; exit 2\n");
    fakeBt.toFile().setExecutable(true);
  }

  /** One run of the tool; returns what it printed. */
  private static String install(boolean launch) throws Exception {
    Files.deleteIfExists(fake.resolve("log"));
    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    List<String> args = new ArrayList<>(List.of("--package", "dev.t.app", "--split", "base=" + dir.resolve("base.apk"), "--split", "dart=" + dir.resolve("dart.apk"), "--split", "lib=" + dir.resolve("lib.apk")));
    if (!launch) args.add("--no-launch");
    new Install().execute(args.toArray(new String[0]), Map.of("ANDROID_HOME", sdk.toString()), new PrintStream(buf, true, StandardCharsets.UTF_8));
    return buf.toString(StandardCharsets.UTF_8);
  }

  /** The split names that the last run handed to `adb install-multiple`, or "" when it ran none. */
  private static String sent() throws Exception {
    StringBuilder sb = new StringBuilder();
    for (String line : log().split("\n")) {
      if (!line.startsWith("install-multiple")) continue;
      for (String n : List.of("base", "dart", "lib")) if (line.contains("/" + n + ".apk")) sb.append(n).append(' ');
    }
    return sb.toString().trim();
  }

  /** Lets every file settle past the shortened quiet time, so that digests are remembered. */
  private static void settle() throws Exception {
    Thread.sleep(150);
  }

  private static int hashed(String out) {
    java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\((\\d+) of \\d+ splits hashed").matcher(out);
    return m.find() ? Integer.parseInt(m.group(1)) : -1;
  }

  private static void freshSplits() throws Exception {
    write(dir.resolve("base.apk"), "base-bytes-0000");
    write(dir.resolve("dart.apk"), "dart-bytes-0000");
    write(dir.resolve("lib.apk"), "lib-bytes-00000");
  }

  private static void resetDeviceState() throws Exception {
    Files.deleteIfExists(fake.resolve("log"));
    Files.deleteIfExists(fake.resolve("bt-argv"));
    Files.deleteIfExists(fake.resolve("bt-pass"));
    Files.deleteIfExists(fake.resolve("installed"));
    Files.deleteIfExists(fake.resolve("other-key"));
    Files.deleteIfExists(fake.resolve("bt-other-key"));
    Files.deleteIfExists(fake.resolve("unauthorized"));
    Files.deleteIfExists(fake.resolve("abilist"));
    Files.deleteIfExists(fake.resolve("abi"));
    Files.deleteIfExists(fake.resolve("tmp/rdf-install-dev.t.app.txt"));
    Files.deleteIfExists(fake.resolve("tmp/rdf-install-dev.t.app.fp"));
  }

  private static void testRoundTrip() throws Exception {
    Install.Stat st = new Install.Stat("/a b/c.apk", 12, 3, 4, "7:9");
    Map<String, Install.Remembered> files = Map.of("dart", new Install.Remembered("abc", st));
    check("installed digests survive a round trip", Install.parseInstalled(Install.render(Map.of("base", "h1"))).equals(Map.of("base", "h1")));
    check("remembered files survive a round trip (path with a space)", Install.parseFiles(Install.renderFiles(files)).equals(files));
    check("damaged remembered lines are dropped", Install.parseFiles("dart abc 12 x 4 7:9 /p\ndart\n\nbase\n").isEmpty());
    check("a quote is escaped for the device shell", Install.quote("a'b").equals("'a'\\''b'"));
  }

  private static void testSequence() throws Exception {
    freshSplits();
    settle();
    String out = install(true);
    check("the first install sends every split", sent().equals("base dart lib"));
    check("the first install hashes every split", hashed(out) == 3);
    check("the app is started", log().contains("monkey -p dev.t.app"));
    String st = Files.readString(fake.resolve("tmp/rdf-install-dev.t.app.txt"));
    check("the state file keeps its old form (name and sha per split), for an older tool", st.lines().count() == 3 && st.lines().allMatch(l -> l.split(" ").length == 2));

    out = install(false);
    check("nothing changed: nothing is sent", sent().isEmpty() && out.contains("up to date"));
    check("nothing changed: nothing is hashed (digests come from the remembered files)", hashed(out) == 0);
    check("no launch asked: the app is not started", !log().contains("monkey"));

    // Same size, different bytes, new mtime.
    write(dir.resolve("dart.apk"), "dart-bytes-1111");
    settle();
    out = install(false);
    check("same size and new mtime: the split is sent again", sent().equals("dart"));
    check("same size and new mtime: only the changed split is hashed", hashed(out) == 1);
    settle();
    install(false);

    // New bytes of the same size under the old mtime: ctime still moves.
    Path lib = dir.resolve("lib.apk");
    FileTime old = Files.getLastModifiedTime(lib);
    write(lib, "lib-bytes-22222");
    Files.setLastModifiedTime(lib, old);
    check("the test restored the mtime", Files.getLastModifiedTime(lib).equals(old));
    settle();
    install(false);
    check("same size and same mtime, new bytes: the split is sent again", sent().equals("lib"));
    settle();
    install(false);

    // A file renamed over the split, with its size and mtime.
    Path dart = dir.resolve("dart.apk");
    FileTime dm = Files.getLastModifiedTime(dart);
    Path other = dir.resolve("other.tmp");
    write(other, "dart-bytes-3333");
    Files.setLastModifiedTime(other, dm);
    Files.move(other, dart, StandardCopyOption.REPLACE_EXISTING);
    settle();
    install(false);
    check("a file moved over the split: it is sent again", sent().equals("dart"));
    settle();
    install(false);

    // Touched but the same bytes: hashed, equal, nothing sent.
    Files.setLastModifiedTime(dart, FileTime.fromMillis(1_000_000_000_000L));
    settle();
    out = install(false);
    check("touched, same bytes: nothing is sent", sent().isEmpty());
    check("touched, same bytes: that split is hashed once", hashed(out) == 1);
    out = install(false);
    check("after that it is remembered again", hashed(out) == 0);

    // A damaged state: remembered digest lines for another file path do not count.
    Path state = fake.resolve("tmp/rdf-install-dev.t.app.fp");
    String text = Files.readString(state).replace(dir.toRealPath().toString(), "/elsewhere");
    Files.writeString(state, text);
    out = install(false);
    check("remembered lines of another path are not used", hashed(out) == 3 && sent().isEmpty());

    // The base split changed: everything is sent.
    write(dir.resolve("base.apk"), "base-bytes-9999");
    settle();
    install(false);
    check("a changed base sends every split", sent().equals("base dart lib"));

    // The device lost the app but kept its state file.
    Files.delete(fake.resolve("installed"));
    settle();
    out = install(false);
    check("an app the device lost is installed again, whatever the state file says", sent().equals("base dart lib"));
  }

  private static void testFreshFileIsNotRemembered() throws Exception {
    freshSplits();
    Files.deleteIfExists(fake.resolve("installed"));
    Files.deleteIfExists(fake.resolve("tmp/rdf-install-dev.t.app.txt"));
    Files.deleteIfExists(fake.resolve("tmp/rdf-install-dev.t.app.fp"));
    Install.quietNanos = 2_000_000_000L;
    install(false);
    String out = install(false);
    check("files written a moment ago are hashed again (the file system clock is coarse)", hashed(out) == 3 && sent().isEmpty());
    Install.quietNanos = 50_000_000L;
  }

  /** The app is on the device with another key (a stock Flutter build): the message says why and how to uninstall. */
  private static void testOtherKey() throws Exception {
    // Installed, but not by this tool: no state file.
    freshSplits();
    Files.writeString(fake.resolve("installed"), "");
    Files.deleteIfExists(fake.resolve("tmp/rdf-install-dev.t.app.txt"));
    Files.deleteIfExists(fake.resolve("tmp/rdf-install-dev.t.app.fp"));
    Files.writeString(fake.resolve("other-key"), "");
    String message = null;
    try {
      install(false);
    } catch (RuntimeException e) {
      message = e.getMessage();
    } finally {
      Files.delete(fake.resolve("other-key"));
    }
    check("another key: the install fails", message != null);
    if (message == null) return;
    check("another key: adb's answer is kept", message.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE"));
    check("another key: the reason is given", message.contains("installed on the device with another signing key"));
    check("another key: the uninstall command is given", message.contains(sdk.resolve("platform-tools/adb") + " uninstall dev.t.app"));
  }

  private static void testKeyResolution() throws Exception {
    Path ws = dir.resolve("ws-keys");
    Files.createDirectories(ws.resolve("android/app"));

    // 1. Missing key names android/key.properties, ANDROID_KEYSTORE_*, and --debug-key.
    String missingMsg = null;
    try {
      Install.resolveKey(ws, ws, Map.of(), null, "release", true);
    } catch (Install.Fail f) {
      missingMsg = f.getMessage();
    }
    check("missing key error names android/key.properties", missingMsg != null && missingMsg.contains("android/key.properties"));
    check("missing key error names ANDROID_KEYSTORE_FILE", missingMsg != null && missingMsg.contains("ANDROID_KEYSTORE_FILE"));
    check("missing key error names ANDROID_KEYSTORE_PASSWORD", missingMsg != null && missingMsg.contains("ANDROID_KEYSTORE_PASSWORD"));
    check("missing key error names ANDROID_KEY_ALIAS", missingMsg != null && missingMsg.contains("ANDROID_KEY_ALIAS"));
    check("missing key error names ANDROID_KEY_PASSWORD", missingMsg != null && missingMsg.contains("ANDROID_KEY_PASSWORD"));
    check("missing key error names --debug-key", missingMsg != null && missingMsg.contains("--debug-key"));

    // 2. Environment variables resolve the key.
    Install.SigningKey envKey = Install.resolveKey(ws, ws, Map.of(
        "ANDROID_KEYSTORE_FILE", keystore.toString(),
        "ANDROID_KEYSTORE_PASSWORD", storePassword,
        "ANDROID_KEY_ALIAS", keyAlias,
        "ANDROID_KEY_PASSWORD", storePassword), null, "release", true);
    check("env key resolves keystore and private key", envKey.privateKey != null && envKey.store.equals(keystore));

    // 3. android/key.properties resolves storeFile relative to android/app.
    Path appStore = ws.resolve("android/app/upload.p12");
    Files.copy(keystore, appStore, StandardCopyOption.REPLACE_EXISTING);
    write(ws.resolve("android/key.properties"),
        "storeFile=upload.p12\nstorePassword=" + storePassword + "\nkeyAlias=" + keyAlias + "\nkeyPassword=" + storePassword + "\n");
    Install.SigningKey propKey = Install.resolveKey(ws, ws, Map.of(), null, "release", true);
    check("key.properties resolves storeFile relative to android/app", propKey.privateKey != null && propKey.store.equals(appStore));

    // 4. --key-properties resolves storeFile relative to the properties file itself.
    Path customProps = ws.resolve("custom/my.properties");
    write(customProps,
        "storeFile=" + keystore.toAbsolutePath() + "\nstorePassword=" + storePassword + "\nkeyAlias=" + keyAlias + "\n");
    Install.SigningKey customKey = Install.resolveKey(ws, ws, Map.of(), "custom/my.properties", "release", true);
    check("--key-properties defaults keyPassword to storePassword", customKey.keyPassword.equals(storePassword) && customKey.privateKey != null);
  }

  private static void testReleaseSignAndCleanup() throws Exception {
    resetDeviceState();
    Path ws = dir.resolve("ws-sign");
    Files.createDirectories(ws.resolve("android/app"));
    Path unsigned = dir.resolve("app_release_apk-unsigned.apk");
    write(unsigned, "unsigned-apk-bytes");
    write(ws.resolve("android/key.properties"),
        "storeFile=" + keystore.toAbsolutePath() + "\nstorePassword=" + storePassword + "\nkeyAlias=" + keyAlias + "\nkeyPassword=" + storePassword + "\n");

    AtomicReference<Path> seenTempDir = new AtomicReference<>();
    AtomicReference<String> seenAlias = new AtomicReference<>();
    Install installer = new Install((key, in, out, minSdk, v1, v2, v3) -> {
      seenTempDir.set(out.getParent());
      seenAlias.set(key.keyAlias);
      write(out, "signed[" + key.keyAlias + "]:" + Files.readString(in));
    }, null);

    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    installer.execute(
        new String[] {
            "--package", "dev.t.app",
            "--needs-sign",
            "--split", "base=" + unsigned
        },
        Map.of(
            "ANDROID_HOME", sdk.toString(),
            "BUILD_WORKSPACE_DIRECTORY", ws.toString()),
        new PrintStream(buf, true, StandardCharsets.UTF_8));
    Path tmp = seenTempDir.get();
    check("release sign wrote into a temp dir", tmp != null);
    check("release sign used key.properties alias", keyAlias.equals(seenAlias.get()));
    check("install-multiple received the temp signed APK", log().contains(tmp.resolve("base.apk").toString()));
    check("temp dir is deleted after install", tmp != null && !Files.exists(tmp));
    check("password never appears in install output", !buf.toString(StandardCharsets.UTF_8).contains(storePassword));

    // Temp dir is also deleted when adb fails.
    resetDeviceState();
    Files.writeString(fake.resolve("other-key"), "");
    seenTempDir.set(null);
    String err = null;
    try {
      installer.execute(
          new String[] {"--package", "dev.t.app", "--needs-sign", "--split", "base=" + unsigned},
          Map.of("ANDROID_HOME", sdk.toString(), "BUILD_WORKSPACE_DIRECTORY", ws.toString()),
          new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    } catch (Install.Fail f) {
      err = f.getMessage();
    }
    check("failed release install reports signature mismatch", err != null && err.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE"));
    check("temp dir is deleted even on install failure", seenTempDir.get() != null && !Files.exists(seenTempDir.get()));

    // --debug-key signs with the provided debug keystore and skips key.properties.
    resetDeviceState();
    Path wsNoProps = dir.resolve("ws-debugkey");
    Files.createDirectories(wsNoProps);
    seenTempDir.set(null);
    seenAlias.set(null);
    installer.execute(
        new String[] {
            "--package", "dev.t.app",
            "--needs-sign",
            "--debug-key",
            "--debug-keystore", keystore.toString(),
            "--debug-alias", keyAlias,
            "--debug-store-pass", storePassword,
            "--debug-key-pass", storePassword,
            "--split", "base=" + unsigned
        },
        Map.of("ANDROID_HOME", sdk.toString(), "BUILD_WORKSPACE_DIRECTORY", wsNoProps.toString()),
        new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    check("--debug-key signed and installed cleanly", Files.exists(fake.resolve("installed")) && keyAlias.equals(seenAlias.get()));
    check("--debug-key deleted temp dir", seenTempDir.get() != null && !Files.exists(seenTempDir.get()));

    // Explicit --key-properties signs even when --needs-sign is not set (e.g. profile variant).
    resetDeviceState();
    seenTempDir.set(null);
    seenAlias.set(null);
    installer.execute(
        new String[] {
            "--package", "dev.t.app",
            "--key-properties", ws.resolve("android/key.properties").toString(),
            "--split", "base=" + unsigned
        },
        Map.of("ANDROID_HOME", sdk.toString(), "BUILD_WORKSPACE_DIRECTORY", wsNoProps.toString()),
        new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    check("--key-properties without --needs-sign signs and installs", Files.exists(fake.resolve("installed")) && keyAlias.equals(seenAlias.get()));
    check("--key-properties without --needs-sign deleted temp dir", seenTempDir.get() != null && !Files.exists(seenTempDir.get()));

    // Empty ANDROID_HOME falls back to ANDROID_SDK_ROOT.
    Path resolved = Install.resolveAdb(Map.of("ANDROID_HOME", "", "ANDROID_SDK_ROOT", sdk.toString()));
    check("empty ANDROID_HOME falls back to ANDROID_SDK_ROOT",
        resolved != null && resolved.equals(sdk.resolve("platform-tools/adb").toAbsolutePath()));
  }

  private static void testSplitPerAbiSelection() throws Exception {
    resetDeviceState();
    Path arm64 = dir.resolve("app_arm64.apk");
    Path armv7 = dir.resolve("app_armv7.apk");
    Path x64 = dir.resolve("app_x64.apk");
    Path fat = dir.resolve("app_fat.apk");
    write(arm64, "arm64");
    write(armv7, "armv7");
    write(x64, "x64");
    write(fat, "fat");

    write(fake.resolve("abilist"), "x86,armeabi-v7a,armeabi\n");
    List<Path> signedInputs = new ArrayList<>();
    Install installer = new Install((key, in, out, minSdk, v1, v2, v3) -> {
      signedInputs.add(in);
      write(out, "signed:" + Files.readString(in));
    }, null);

    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    installer.execute(
        new String[] {
            "--package", "dev.t.app",
            "--needs-sign",
            "--debug-key",
            "--debug-keystore", keystore.toString(),
            "--debug-alias", keyAlias,
            "--debug-store-pass", storePassword,
            "--debug-key-pass", storePassword,
            "--split", "base=" + fat,
            "--abi-apk", "arm64-v8a=" + arm64,
            "--abi-apk", "armeabi-v7a=" + armv7,
            "--abi-apk", "x86_64=" + x64
        },
        Map.of("ANDROID_HOME", sdk.toString(), "BUILD_WORKSPACE_DIRECTORY", dir.toString()),
        new PrintStream(buf, true, StandardCharsets.UTF_8));
    check("split_per_abi picks first matching ABI from ro.product.cpu.abilist", signedInputs.equals(List.of(armv7)));
    check("split_per_abi logs selected ABI", buf.toString(StandardCharsets.UTF_8).contains("selected armeabi-v7a APK"));

    // No matching ABI fails clearly.
    resetDeviceState();
    write(fake.resolve("abilist"), "riscv64\n");
    String mismatch = null;
    try {
      installer.execute(
          new String[] {
              "--package", "dev.t.app",
              "--split", "base=" + fat,
              "--abi-apk", "arm64-v8a=" + arm64,
              "--abi-apk", "armeabi-v7a=" + armv7
          },
          Map.of("ANDROID_HOME", sdk.toString(), "BUILD_WORKSPACE_DIRECTORY", dir.toString()),
          new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    } catch (Install.Fail f) {
      mismatch = f.getMessage();
    }
    check("unmatched ABI fails naming device ABIs and APK ABIs",
        mismatch != null && mismatch.contains("riscv64") && mismatch.contains("arm64-v8a"));
  }

  private static void testFromBundleAndPasswordSecurity() throws Exception {
    resetDeviceState();
    Path ws = dir.resolve("ws-bundle");
    Files.createDirectories(ws);
    Path aab = dir.resolve("app_release.aab");
    write(aab, "bundle-bytes");

    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    new Install().execute(
        new String[] {
            "--package", "dev.t.app",
            "--needs-sign",
            "--from-bundle",
            "--bundle", aab.toString(),
            "-s", "emulator-5554",
            "--no-launch"
        },
        Map.of(
            "ANDROID_HOME", sdk.toString(),
            "RDF_BUNDLETOOL_BIN", fake.resolve("bin/fake-bundletool").toString(),
            "BUILD_WORKSPACE_DIRECTORY", ws.toString(),
            "ANDROID_KEYSTORE_FILE", keystore.toString(),
            "ANDROID_KEYSTORE_PASSWORD", storePassword,
            "ANDROID_KEY_ALIAS", keyAlias,
            "ANDROID_KEY_PASSWORD", storePassword),
        new PrintStream(buf, true, StandardCharsets.UTF_8));

    String btArgv = Files.readString(fake.resolve("bt-argv"));
    String btPass = Files.readString(fake.resolve("bt-pass"));
    String printed = buf.toString(StandardCharsets.UTF_8);
    check("--from-bundle invokes build-apks with --connected-device", btArgv.contains("build-apks") && btArgv.contains("--connected-device"));
    check("--from-bundle passes --device-id=emulator-5554", btArgv.contains("--device-id=emulator-5554"));
    check("--from-bundle uses file: for keystore passwords", btArgv.contains("--ks-pass=file:") && btArgv.contains("--key-pass=file:"));
    check("--from-bundle NEVER puts keystore password in argv", !btArgv.contains(storePassword));
    check("--from-bundle NEVER prints keystore password", !printed.contains(storePassword));
    check("--from-bundle writes keystore password into temp files", btPass.contains("ks=" + storePassword) && btPass.contains("key=" + storePassword));
    check("--from-bundle invokes install-apks with --allow-downgrade", btArgv.contains("install-apks") && btArgv.contains("--allow-downgrade"));
    check("--no-launch does not launch app after --from-bundle", !log().contains("monkey"));
    check("--from-bundle installed the bundle", Files.exists(fake.resolve("installed")));

    // Extract --output= and password file paths from bt-argv and verify temp dir was cleaned up.
    String outputPath = null;
    String ksPassPath = null;
    String keyPassPath = null;
    for (String tok : btArgv.split("\\s+")) {
      if (tok.startsWith("--output=")) outputPath = tok.substring("--output=".length());
      if (tok.startsWith("--ks-pass=file:")) ksPassPath = tok.substring("--ks-pass=file:".length());
      if (tok.startsWith("--key-pass=file:")) keyPassPath = tok.substring("--key-pass=file:".length());
    }
    check("--from-bundle temp apks directory is deleted after run", outputPath != null && !Files.exists(Paths.get(outputPath).getParent()));
    check("--from-bundle temp password files are deleted after run",
        ksPassPath != null && !Files.exists(Paths.get(ksPassPath))
            && keyPassPath != null && !Files.exists(Paths.get(keyPassPath)));

    // Debug-signed variant (--from-bundle without --needs-sign) uses the debug key even when android/key.properties exists.
    resetDeviceState();
    Path wsWithReleaseProps = dir.resolve("ws-profile-bundle");
    Files.createDirectories(wsWithReleaseProps.resolve("android/app"));
    write(wsWithReleaseProps.resolve("android/key.properties"),
        "storeFile=" + keystore.toAbsolutePath() + "\nstorePassword=" + storePassword + "\nkeyAlias=" + keyAlias + "\nkeyPassword=" + storePassword + "\n");
    Path altDebugStore = dir.resolve("keys/alt-debug.p12");
    Files.copy(keystore, altDebugStore, StandardCopyOption.REPLACE_EXISTING);
    new Install().execute(
        new String[] {
            "--package", "dev.t.app",
            "--from-bundle",
            "--bundle", aab.toString(),
            "--debug-keystore", altDebugStore.toString(),
            "--debug-alias", keyAlias,
            "--debug-store-pass", storePassword,
            "--debug-key-pass", storePassword,
            "--no-launch"
        },
        Map.of(
            "ANDROID_HOME", sdk.toString(),
            "RDF_BUNDLETOOL_BIN", fake.resolve("bin/fake-bundletool").toString(),
            "BUILD_WORKSPACE_DIRECTORY", wsWithReleaseProps.toString()),
        new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    String profBtArgv = Files.readString(fake.resolve("bt-argv"));
    check("debug-signed --from-bundle ignores android/key.properties and uses debug keystore",
        profBtArgv.contains("--ks=" + altDebugStore.toAbsolutePath()));

    // Signature mismatch from bundletool gives #407 message with serial.
    Files.writeString(fake.resolve("bt-other-key"), "");
    String btMismatch = null;
    try {
      new Install().execute(
          new String[] {"--package", "dev.t.app", "--needs-sign", "--from-bundle", "--bundle", aab.toString(), "-s", "emulator-5554"},
          Map.of(
              "ANDROID_HOME", sdk.toString(),
              "RDF_BUNDLETOOL_BIN", fake.resolve("bin/fake-bundletool").toString(),
              "BUILD_WORKSPACE_DIRECTORY", ws.toString(),
              "ANDROID_KEYSTORE_FILE", keystore.toString(),
              "ANDROID_KEYSTORE_PASSWORD", storePassword,
              "ANDROID_KEY_ALIAS", keyAlias,
              "ANDROID_KEY_PASSWORD", storePassword),
          new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    } catch (Install.Fail f) {
      btMismatch = f.getMessage();
    }
    check("bundletool signature mismatch includes #407 uninstall command with serial",
        btMismatch != null && btMismatch.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") && btMismatch.contains("-s emulator-5554 uninstall dev.t.app"));
    check("bundletool signature mismatch prints #407 guidance once",
        btMismatch != null && btMismatch.indexOf("another signing key") == btMismatch.lastIndexOf("another signing key"));

    // Unauthorized device reports clear authorization prompt message.
    resetDeviceState();
    Files.writeString(fake.resolve("unauthorized"), "");
    String unauth = null;
    try {
      new Install().execute(
          new String[] {"--package", "dev.t.app", "--split", "base=" + dir.resolve("base.apk"), "-s", "dev-123"},
          Map.of("ANDROID_HOME", sdk.toString()),
          new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    } catch (Install.Fail f) {
      unauth = f.getMessage();
    }
    check("unauthorized device gives clear USB debugging prompt error",
        unauth != null && unauth.contains("unauthorized") && unauth.contains("USB debugging") && unauth.contains("dev-123"));

    // When ANDROID_HOME/ANDROID_SDK_ROOT are unset and adb is on PATH, --from-bundle passes the resolved absolute path (never --adb=adb).
    resetDeviceState();
    Files.deleteIfExists(fake.resolve("bt-argv"));
    new Install().execute(
        new String[] {"--package", "dev.t.app", "--needs-sign", "--from-bundle", "--bundle", aab.toString(), "--no-launch"},
        Map.of(
            "PATH", sdk.resolve("platform-tools") + java.io.File.pathSeparator + System.getenv("PATH"),
            "RDF_BUNDLETOOL_BIN", fake.resolve("bin/fake-bundletool").toString(),
            "BUILD_WORKSPACE_DIRECTORY", ws.toString(),
            "ANDROID_KEYSTORE_FILE", keystore.toString(),
            "ANDROID_KEYSTORE_PASSWORD", storePassword,
            "ANDROID_KEY_ALIAS", keyAlias,
            "ANDROID_KEY_PASSWORD", storePassword),
        new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    String pathAdbBtArgv = Files.readString(fake.resolve("bt-argv"));
    check("--from-bundle resolves adb from PATH to absolute path when ANDROID_HOME unset",
        pathAdbBtArgv.contains("--adb=" + sdk.resolve("platform-tools/adb").toAbsolutePath())
            && !pathAdbBtArgv.contains("--adb=adb"));

    // When neither ANDROID_HOME nor PATH provides adb, --from-bundle omits --adb= instead of passing --adb=adb.
    List<List<String>> recordedBtCalls = new ArrayList<>();
    try {
      new Install(
          (key, in, out, minSdk, v1, v2, v3) -> {},
          (btCallArgs, btCallEnv) -> {
            recordedBtCalls.add(btCallArgs);
            throw new Install.Fail("stop after install-apks capture");
          })
          .execute(
              new String[] {"--package", "dev.t.app", "--needs-sign", "--from-bundle", "--bundle", aab.toString(), "--no-launch"},
              Map.of(
                  "PATH", dir.resolve("empty-path").toString(),
                  "BUILD_WORKSPACE_DIRECTORY", ws.toString(),
                  "ANDROID_KEYSTORE_FILE", keystore.toString(),
                  "ANDROID_KEYSTORE_PASSWORD", storePassword,
                  "ANDROID_KEY_ALIAS", keyAlias,
                  "ANDROID_KEY_PASSWORD", storePassword),
              new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
    } catch (Install.Fail ignored) {
      // Expected sentinel after recording build-apks args.
    }
    check("--from-bundle omits --adb when adb cannot be resolved",
        !recordedBtCalls.isEmpty() && recordedBtCalls.get(0).stream().noneMatch(a -> a.startsWith("--adb=")));

    // Trailing value flags without an argument fail with Install.Fail instead of ArrayIndexOutOfBoundsException.
    for (String trailingFlag : List.of("-s", "--key-properties")) {
      String missingVal = null;
      try {
        new Install().execute(
            new String[] {"--package", "dev.t.app", trailingFlag},
            Map.of("ANDROID_HOME", sdk.toString()),
            new PrintStream(new ByteArrayOutputStream(), true, StandardCharsets.UTF_8));
      } catch (Install.Fail f) {
        missingVal = f.getMessage();
      }
      check("trailing " + trailingFlag + " without value fails cleanly",
          missingVal != null && missingVal.contains(trailingFlag) && missingVal.contains("requires an argument"));
    }
  }

  public static void main(String[] args) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("windows")) {
      System.out.println("ok (skipped: needs a Unix shell)");
      return;
    }
    dir = Files.createTempDirectory("rdf-install-test");
    Install.quietNanos = 50_000_000L;
    setUpKeystore();
    setUpFake();
    testRoundTrip();
    testSequence();
    testFreshFileIsNotRemembered();
    testOtherKey();
    testKeyResolution();
    testReleaseSignAndCleanup();
    testSplitPerAbiSelection();
    testFromBundleAndPasswordSecurity();
    if (failures > 0) System.exit(1);
    System.out.println("ok");
  }
}
