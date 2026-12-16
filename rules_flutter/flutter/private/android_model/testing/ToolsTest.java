// What the build tools of the Android model do that needs AGP's libraries, checked against the
// libraries of the pin of the workspace this test is built in: `tool_lib` is compiled there, so a
// workspace pinned with Android Gradle plugin 8 shows that the tools compile and run against it
// (the R8 setters and the resource parser of plugin 9 are optional), and one pinned with plugin 9
// that they still use them.
//
//   ToolsTest [--verbose-synthetic-names true|false]
//
// `--verbose-synthetic-names` says whether this pin's R8 has `setEnableVerboseSyntheticNames` (R8 of
// plugin 9 does, plugin 8's does not); the test checks the tools agree.
package rules_flutter.android;

import com.android.apksig.ApkSigner;
import com.android.apksig.ApkVerifier;
import com.android.ide.common.symbols.SymbolTable;
import com.android.tools.r8.D8Command;
import com.android.utils.StdLogger;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.InputStream;
import java.io.PrintStream;
import java.io.StringReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.cert.Certificate;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Enumeration;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;
import java.util.zip.CRC32;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

public final class ToolsTest {
  private static final List<String> failures = Collections.synchronizedList(new ArrayList<>());

  private static void check(boolean ok, String message) {
    if (!ok) failures.add(message);
  }

  /** A builder with the setter, and one without. */
  public static final class WithSetter {
    boolean value;

    public WithSetter setFlag(boolean v) {
      value = v;
      return this;
    }
  }

  public static final class WithoutSetter {}

  public static final class Throwing {
    public Throwing setFlag(boolean v) {
      throw new IllegalArgumentException("refused " + v);
    }
  }

  private static void optionalSetters(String verbose) {
    WithSetter with = new WithSetter();
    check(AndroidTool.optionalSetter(with, "setFlag", true) && with.value, "a setter the builder has is called");
    check(!AndroidTool.optionalSetter(new WithoutSetter(), "setFlag", true), "a setter the builder lacks is skipped");
    try {
      AndroidTool.optionalSetter(new Throwing(), "setFlag", true);
      check(false, "a setter that throws fails the command");
    } catch (IllegalStateException e) {
      check(e.getMessage().contains("setFlag") && e.getMessage().contains("refused"), "the failure names the setter and why: " + e.getMessage());
    }
    // The real thing: R8's builders.
    boolean has = true;
    try {
      D8Command.Builder.class.getMethod("setEnableVerboseSyntheticNames", boolean.class);
    } catch (NoSuchMethodException e) {
      has = false;
    }
    check(AndroidTool.optionalSetter(D8Command.builder(), "setEnableVerboseSyntheticNames", true) == has,
        "setEnableVerboseSyntheticNames is called exactly when this R8 has it (has: " + has + ")");
    if (verbose != null) check(has == Boolean.parseBoolean(verbose), "this pin's R8 " + (has ? "has" : "lacks") + " setEnableVerboseSyntheticNames, expected " + verbose);
  }

  private static void resourceParser(Path tmp) throws Exception {
    Path values = Files.createDirectories(tmp.resolve("parse/res/values"));
    Files.writeString(values.resolve("strings.xml"), "<resources><string name=\"app_name\">x</string></resources>");
    SymbolTable platform = SymbolTable.builder().tablePackage("android").build();
    SymbolTable t = Resources.parseSourceSet(tmp.resolve("parse/res").toFile(), platform, "com.example", new StdLogger(StdLogger.Level.ERROR));
    check(t.getSymbols().values().stream().anyMatch(s -> s.getName().equals("app_name")), "the resource parser finds app_name");
  }

  private static void packagingPatterns() {
    Apk.Patterns p = new Apk.Patterns(List.of("lib/arm64-v8a/libc++_shared.so", "/META-INF/LICENSE", "**/*.kotlin_module", "META-INF/*.version"));
    check(p.matches("lib/arm64-v8a/libc++_shared.so"), "a pattern without the leading slash matches");
    check(p.matches("META-INF/LICENSE"), "a pattern with the leading slash matches");
    check(p.matches("META-INF/a/b.kotlin_module"), "a pattern that starts with ** matches at any depth");
    check(p.matches("META-INF/x.version"), "a one-level glob without the slash matches");
    check(!p.matches("lib/x86_64/libc++_shared.so"), "another ABI does not match");
    check(!p.matches("META-INF/a/x.version"), "* does not cross a directory");
    check(!p.matches("x/lib/arm64-v8a/libc++_shared.so"), "a pattern is anchored at the root");
  }

  private static void zip(Path out, String... namesAndContents) throws Exception {
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(out))) {
      for (int i = 0; i < namesAndContents.length; i += 2) {
        z.putNextEntry(new ZipEntry(namesAndContents[i]));
        z.write(namesAndContents[i + 1].getBytes(StandardCharsets.UTF_8));
        z.closeEntry();
      }
    }
  }

  private static List<String> names(Path zip) throws Exception {
    List<String> out = new ArrayList<>();
    try (ZipFile z = new ZipFile(zip.toFile())) {
      z.stream().forEach(e -> out.add(e.getName()));
    }
    return out;
  }

  private static void javaResources(Path tmp) throws Exception {
    // Two AARs served under a .jar name: R.txt differs, as the issue's two artifacts do.
    Path aar1 = tmp.resolve("aar1.jar");
    Path aar2 = tmp.resolve("aar2.jar");
    Path lib = tmp.resolve("lib.jar");
    zip(aar1, "AndroidManifest.xml", "<manifest/>", "classes.jar", "one", "R.txt", "one");
    zip(aar2, "AndroidManifest.xml", "<manifest/>", "classes.jar", "two", "R.txt", "two");
    zip(lib, "META-INF/services/x.Y", "x.Z", "AndroidManifest.xml", "a jar with a manifest and no classes.jar is a jar", "R.txt", "kept");
    Path out = tmp.resolve("res.jar");
    Apk.mergeJavaResources(out, List.of(aar1.toString(), aar2.toString(), lib.toString()), List.of(), List.of(), List.of(), Apk.DEFLATE_FAST);
    List<String> got = names(out);
    check(got.contains("META-INF/services/x.Y"), "a jar's resources are kept: " + got);
    check(got.contains("R.txt") && got.contains("AndroidManifest.xml"), "only an archive with classes.jar is an AAR: " + got);
    try (ZipFile z = new ZipFile(out.toFile())) {
      check(new String(z.getInputStream(z.getEntry("R.txt")).readAllBytes(), StandardCharsets.UTF_8).equals("kept"), "R.txt is the jar's, not an AAR's");
    }
    check(!got.contains("classes.jar"), "classes.jar of an AAR is not a Java resource: " + got);
  }

  private static void resourceDirectories(Path tmp) throws Exception {
    Path base = tmp.resolve("rc/main/res/values");
    Path overlay = tmp.resolve("rc/uk/res/values");
    Files.createDirectories(base);
    Files.createDirectories(overlay);
    Files.writeString(base.resolve("styles.xml"), "<resources>\n<style name=\"LaunchTheme\"/>\n<style name=\"NormalTheme\"/>\n</resources>\n");
    Files.writeString(overlay.resolve("styles.xml"), "<resources>\n<style name=\"NormalTheme\"/>\n</resources>\n");
    Files.writeString(overlay.resolve("other.xml"), "<resources>\n<string name=\"s\">x</string>\n</resources>\n");
    Path out = tmp.resolve("rc/out.flata.zip");
    ByteArrayOutputStream err = new ByteArrayOutputStream();
    int code = Resources.rescompile(List.of("--out", out.toString(), "--aapt2", "none",
        base.resolve("styles.xml").toString(), overlay.resolve("other.xml").toString(), overlay.resolve("styles.xml").toString()), new PrintStream(err));
    check(code == 0, "rescompile fails: " + err);
    List<String> got = names(out);
    List<String> want = List.of("000_values_styles.arsc.flat", "001_values_other.arsc.flat", "001_values_styles.arsc.flat");
    check(got.equals(want), "the zip holds each source set's files under its own prefix, in order: " + got);
    try (ZipFile z = new ZipFile(out.toFile())) {
      byte[] first = z.getInputStream(z.getEntry("000_values_styles.arsc.flat")).readAllBytes();
      byte[] second = z.getInputStream(z.getEntry("001_values_styles.arsc.flat")).readAllBytes();
      check(!java.util.Arrays.equals(first, second), "the base file's resources are not replaced by the overlay file");
      check(new String(first, StandardCharsets.ISO_8859_1).contains("LaunchTheme"), "the base file still has LaunchTheme");
    }
  }

  private static Path script(Path tmp, String name, String body) throws Exception {
    Path s = tmp.resolve(name);
    Files.writeString(s, "#!/bin/sh\n" + body + "\n");
    s.toFile().setExecutable(true);
    return s;
  }

  private static void strip(Path tmp) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("win")) return;
    Path lib = tmp.resolve("libx.so");
    Files.writeString(lib, "library");
    // llvm-strip: `--strip-unneeded -o out in`.
    Path works = script(tmp, "strip_ok", "cp \"$4\" \"$3\"; printf '!' >> \"$3\"");
    Path fails = script(tmp, "strip_bad", "echo 'error: section header is malformed' >&2; printf 'partial' > \"$3\"; exit 1");
    ByteArrayOutputStream err = new ByteArrayOutputStream();
    Path out = tmp.resolve("ok.so");
    Apk.stripLibrary(works.toString(), lib, out, new PrintStream(err));
    check(Files.readString(out).equals("library!") && err.size() == 0, "a library the tool strips is the tool's output, with no warning");
    Path outBad = tmp.resolve("bad.so");
    Apk.stripLibrary(fails.toString(), lib, outBad, new PrintStream(err));
    String warning = err.toString(StandardCharsets.UTF_8);
    check(Files.readString(outBad).equals("library"), "a library the tool cannot strip is packaged as it is");
    check(warning.contains("warning: Unable to strip library") && warning.contains("error 1") && warning.contains("malformed"), "the warning names the library and the tool's message: " + warning);
    try {
      Apk.stripLibrary(tmp.resolve("no-such-llvm-strip").toString(), lib, tmp.resolve("x.so"), new PrintStream(err));
      check(false, "a strip program that cannot be started fails");
    } catch (java.io.IOException expected) {
      // An error naming the program, not a warning.
    }
  }

  /** One class, as bytecode: what D8 dexes below. */
  private static byte[] helloClass() {
    org.objectweb.asm.ClassWriter w = new org.objectweb.asm.ClassWriter(0);
    w.visit(org.objectweb.asm.Opcodes.V11, org.objectweb.asm.Opcodes.ACC_PUBLIC, "p/Hello", null, "java/lang/Object", null);
    org.objectweb.asm.MethodVisitor m = w.visitMethod(org.objectweb.asm.Opcodes.ACC_PUBLIC, "<init>", "()V", null, null);
    m.visitCode();
    m.visitVarInsn(org.objectweb.asm.Opcodes.ALOAD, 0);
    m.visitMethodInsn(org.objectweb.asm.Opcodes.INVOKESPECIAL, "java/lang/Object", "<init>", "()V", false);
    m.visitInsn(org.objectweb.asm.Opcodes.RETURN);
    m.visitMaxs(1, 1);
    m.visitEnd();
    w.visitEnd();
    return w.toByteArray();
  }

  /** D8 through the tool, with the builder options of this pin's R8. */
  private static void dexing(Path tmp) throws Exception {
    Path jar = tmp.resolve("hello.jar");
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(jar))) {
      z.putNextEntry(new ZipEntry("p/Hello.class"));
      z.write(helloClass());
      z.closeEntry();
    }
    Path out = tmp.resolve("hello-dex.zip");
    Dexing.dex(List.of("--min-api", "24", "--output", out.toString(), "--globals", tmp.resolve("globals").toString(), jar.toString()), System.err);
    check(names(out).equals(List.of("classes.dex")), "D8 writes classes.dex: " + names(out));
  }

  private static void nativeAssets(Path tmp) throws Exception {
    String[] targets = {"android_arm", "android_arm64", "android_x64"};
    List<String> args = new ArrayList<>(List.of("--out", tmp.resolve("merged.json").toString()));
    for (String t : targets) {
      Path dir = Files.createDirectories(tmp.resolve("na/" + t));
      Files.writeString(dir.resolve("NativeAssetsManifest.json"),
          "{\"format-version\":[1,0,0],\"native-assets\":{\"" + t + "\":{\"package:jni/jni.dart\":[\"relative\",\"libdartjni.so\"]}}}");
      args.add(dir.toString());
    }
    ByteArrayOutputStream err = new ByteArrayOutputStream();
    check(Apk.nativeAssets(args, new PrintStream(err)) == 0, "nativeassets fails: " + err);
    JsonObject merged = JsonParser.parseString(Files.readString(tmp.resolve("merged.json"))).getAsJsonObject();
    JsonObject assets = merged.getAsJsonObject("native-assets");
    for (String t : targets) check(assets.has(t), "the merged manifest lists " + t + ": " + merged);
    check(merged.get("format-version").toString().equals("[1,0,0]"), "the format version is kept: " + merged);
    check(assets.keySet().size() == targets.length, "the merged manifest lists nothing else: " + merged);
    Path none = Files.createDirectories(tmp.resolve("na/none"));
    try {
      Apk.nativeAssets(List.of("--out", tmp.resolve("x.json").toString(), none.toString()), new PrintStream(err));
      check(false, "a payload without a manifest fails");
    } catch (java.io.IOException e) {
      check(e.getMessage().contains("NativeAssetsManifest.json"), "the failure names the file: " + e.getMessage());
    }
  }

  /** A debug split's payload packed from where its files are is the APK of the zip part it replaces, byte for byte. */
  private static void storedPayload(Path tmp) throws Exception {
    Path assets = Files.createDirectories(tmp.resolve("sp/assets"));
    Files.createDirectories(assets.resolve("fonts"));
    Files.writeString(assets.resolve("AssetManifest.bin"), "manifest");
    Files.writeString(assets.resolve("zz.txt"), "last");
    Files.writeString(assets.resolve("fonts/a.ttf"), "font");
    Files.writeString(assets.resolve("NativeAssetsManifest.json"), "{\"one\":1}");
    Files.writeString(assets.resolve("kernel_blob.bin"), "stale kernel the overlay replaces");
    Path na = Files.writeString(tmp.resolve("sp/na.json"), "{\"all\":3}");
    Path kernel = Files.writeString(tmp.resolve("sp/kernel"), "the kernel");
    Path vm = Files.writeString(tmp.resolve("sp/vm"), "vm snapshot");
    Path merged = Files.createDirectories(tmp.resolve("sp/merged"));
    for (String f : List.of("AssetManifest.bin", "zz.txt", "fonts/a.ttf", "NativeAssetsManifest.json")) {
      Files.createDirectories(merged.resolve(f).getParent());
      Files.copy(assets.resolve(f), merged.resolve(f));
    }
    Files.copy(kernel, merged.resolve("kernel_blob.bin"));
    Files.copy(vm, merged.resolve("vm_snapshot_data"));
    String prefix = "assets/flutter_assets";
    Path part = tmp.resolve("sp/part.zip");
    Apk.zip(List.of("--store", "--out", part.toString(), prefix + "/NativeAssetsManifest.json=" + na, prefix + "=" + merged));
    Path viaZip = tmp.resolve("sp/via-zip.apk");
    Apk.pack(List.of("--unsigned", "--out", viaZip.toString(), "--zip", part.toString()));
    Path direct = tmp.resolve("sp/direct.apk");
    Apk.pack(List.of("--unsigned", "--out", direct.toString(),
        "--stored-file", prefix + "/NativeAssetsManifest.json=" + na,
        "--stored-tree", prefix + "=" + assets,
        "--stored-overlay", prefix + "/kernel_blob.bin=" + kernel,
        "--stored-overlay", prefix + "/vm_snapshot_data=" + vm));
    check(Arrays.equals(Files.readAllBytes(viaZip), Files.readAllBytes(direct)),
        "the payload packed directly is the zip part's, byte for byte: " + names(viaZip) + " against " + names(direct));
    check(names(direct).equals(List.of(prefix + "/NativeAssetsManifest.json", prefix + "/AssetManifest.bin", prefix + "/fonts/a.ttf",
        prefix + "/kernel_blob.bin", prefix + "/vm_snapshot_data", prefix + "/zz.txt")),
        "the files of a payload are the files first, then the rest by name: " + names(direct));
    try (ZipFile z = new ZipFile(direct.toFile())) {
      check(z.stream().allMatch(e -> e.getMethod() == ZipEntry.STORED), "every file of a payload is stored");
      check(new String(z.getInputStream(z.getEntry(prefix + "/kernel_blob.bin")).readAllBytes(), StandardCharsets.UTF_8).equals("the kernel"),
          "an overlay replaces the tree's file of its name");
    }
  }

  /** Bundle.deflate writes the exact bytes java.util.zip.ZipOutputStream writes. */
  private static void bundleDeflate(Path tmp) throws Exception {
    Path stored = tmp.resolve("bd-stored.aab");
    Path expected = tmp.resolve("bd-expected.aab");
    Path actual = tmp.resolve("bd-actual.aab");
    byte[] payload = "classes-dex-content".repeat(500).getBytes(StandardCharsets.UTF_8);
    try (ZipOutputStream zs = new ZipOutputStream(Files.newOutputStream(stored));
        ZipOutputStream ze = new ZipOutputStream(Files.newOutputStream(expected))) {
      java.util.zip.CRC32 crc = new java.util.zip.CRC32();
      crc.update(payload);
      ZipEntry se = new ZipEntry("base/dex/classes.dex");
      se.setTime(1700000000000L);
      se.setMethod(ZipEntry.STORED);
      se.setSize(payload.length);
      se.setCompressedSize(payload.length);
      se.setCrc(crc.getValue());
      zs.putNextEntry(se);
      zs.write(payload);
      zs.closeEntry();

      ZipEntry ee = new ZipEntry("base/dex/classes.dex");
      ee.setTime(1700000000000L);
      ze.putNextEntry(ee);
      ze.write(payload);
      ze.closeEntry();
    }
    Bundle.deflate(stored, actual);
    check(Arrays.equals(Files.readAllBytes(expected), Files.readAllBytes(actual)),
        "Bundle.deflate matches ZipOutputStream byte-for-byte");
  }

  /** Creates a minimal `android.jar` carrying `android.R$attr` for concurrent `symbols` stress tests. */
  private static Path stubAndroidJar(Path out) throws Exception {
    org.objectweb.asm.ClassWriter w = new org.objectweb.asm.ClassWriter(0);
    w.visit(org.objectweb.asm.Opcodes.V11, org.objectweb.asm.Opcodes.ACC_PUBLIC, "android/R$attr", null, "java/lang/Object", null);
    w.visitField(org.objectweb.asm.Opcodes.ACC_PUBLIC | org.objectweb.asm.Opcodes.ACC_STATIC | org.objectweb.asm.Opcodes.ACC_FINAL,
        "text", "I", null, 0x0101014f).visitEnd();
    w.visitEnd();
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(out))) {
      z.putNextEntry(new ZipEntry("android/R$attr.class"));
      z.write(w.toByteArray());
      z.closeEntry();
    }
    return out;
  }

  /** Creates a real PKCS12 debug keystore using `keytool`, or returns null if `keytool` is absent. */
  private static Path createDebugKeystore(Path ks) throws Exception {
    String keytool = Path.of(System.getProperty("java.home"), "bin",
        System.getProperty("os.name").toLowerCase().contains("win") ? "keytool.exe" : "keytool").toString();
    if (!Files.isExecutable(Path.of(keytool))) return null;
    Process kp = new ProcessBuilder(keytool, "-genkeypair", "-v", "-keystore", ks.toString(),
        "-storetype", "PKCS12", "-storepass", "android", "-alias", "androiddebugkey",
        "-keypass", "android", "-keyalg", "RSA", "-keysize", "2048", "-validity", "365",
        "-dname", "CN=Android Debug,O=Android,C=US").redirectErrorStream(true).start();
    String kpOut = new String(kp.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    check(kp.waitFor() == 0, "keytool failed: " + kpOut);
    return ks;
  }

  private static String sha256(byte[] data) throws Exception {
    return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(data));
  }

  private static final class AabSpec {
    final String name;
    final byte[] data;
    final long timeMs;
    final boolean alreadyDeflated;

    AabSpec(String name, byte[] data, long timeMs, boolean alreadyDeflated) {
      this.name = name;
      this.data = data;
      this.timeMs = timeMs;
      this.alreadyDeflated = alreadyDeflated;
    }
  }

  private static void writeStoredBundle(Path out, List<AabSpec> specs) throws Exception {
    try (ZipOutputStream zs = new ZipOutputStream(Files.newOutputStream(out))) {
      for (AabSpec s : specs) {
        ZipEntry e = new ZipEntry(s.name);
        e.setTime(s.timeMs);
        if (s.alreadyDeflated) {
          e.setMethod(ZipEntry.DEFLATED);
        } else {
          CRC32 crc = new CRC32();
          crc.update(s.data);
          e.setMethod(ZipEntry.STORED);
          e.setSize(s.data.length);
          e.setCompressedSize(s.data.length);
          e.setCrc(crc.getValue());
        }
        zs.putNextEntry(e);
        zs.write(s.data);
        zs.closeEntry();
      }
    }
  }

  private static void assertStreamSignMatchesTwoPass(
      String label, Path dir, Path stored, ApkSigner.SignerConfig signer, int minSdk, byte[] expectedCertDer, boolean expectApkVerifier)
      throws Exception {
    Path twoPassUnsigned = dir.resolve(label + "-twopass-unsigned.aab");
    Path twoPassSigned = dir.resolve(label + "-twopass-signed.aab");
    Path streamSigned = dir.resolve(label + "-stream-signed.aab");
    Path nullSignerOut = dir.resolve(label + "-null-signer.aab");

    BundleDeflate.deflate(stored, twoPassUnsigned);
    new ApkSigner.Builder(List.of(signer))
        .setInputApk(twoPassUnsigned.toFile())
        .setOutputApk(twoPassSigned.toFile())
        .setMinSdkVersion(minSdk)
        .setV1SigningEnabled(true)
        .setV2SigningEnabled(false)
        .setV3SigningEnabled(false)
        .setV4SigningEnabled(false)
        .build()
        .sign();

    Bundle.deflate(stored, streamSigned, signer, minSdk);
    Bundle.deflate(stored, nullSignerOut, null, minSdk);

    byte[] twoPassBytes = Files.readAllBytes(twoPassSigned);
    byte[] streamBytes = Files.readAllBytes(streamSigned);
    check(Arrays.equals(twoPassBytes, streamBytes) && sha256(twoPassBytes).equals(sha256(streamBytes)),
        label + ": stream-signed bytes differ from two-pass BundleDeflate + ApkSigner ("
            + streamBytes.length + " vs " + twoPassBytes.length + ", sha256 "
            + sha256(streamBytes) + " vs " + sha256(twoPassBytes) + ")");
    check(Arrays.equals(Files.readAllBytes(twoPassUnsigned), Files.readAllBytes(nullSignerOut)),
        label + ": Bundle.deflate with signer == null differs from BundleDeflate.deflate");

    if (expectApkVerifier) {
      // Verify with apksig ApkVerifier (v1-only).
      ApkVerifier.Result vr = new ApkVerifier.Builder(streamSigned.toFile())
          .setMinCheckedPlatformVersion(minSdk)
          .setMaxCheckedPlatformVersion(Math.max(minSdk, 23))
          .build()
          .verify();
      check(vr.isVerified() && vr.isVerifiedUsingV1Scheme() && !vr.isVerifiedUsingV2Scheme() && !vr.isVerifiedUsingV3Scheme()
              && vr.getErrors().isEmpty(),
          label + ": ApkVerifier failed: verified=" + vr.isVerified() + " v1=" + vr.isVerifiedUsingV1Scheme()
              + " errors=" + vr.getErrors());
    }

    // Also verify JAR entries with java.util.jar.JarFile for SHA-256 signatures (minSdk >= 18; modern JDKs disable SHA-1 JAR verification).
    if (expectedCertDer != null && minSdk >= 18) {
      try (JarFile jar = new JarFile(streamSigned.toFile(), true)) {
        byte[] buf = new byte[8192];
        for (Enumeration<JarEntry> en = jar.entries(); en.hasMoreElements();) {
          JarEntry je = en.nextElement();
          if (je.isDirectory() || je.getName().startsWith("META-INF/")) continue;
          try (InputStream in = jar.getInputStream(je)) {
            while (in.read(buf) >= 0) {}
          }
          Certificate[] certs = je.getCertificates();
          check(certs != null && certs.length > 0 && Arrays.equals(certs[0].getEncoded(), expectedCertDer),
              label + ": JarFile verification failed for " + je.getName());
        }
      }
    }
  }

  /** Stream-signing during Bundle.deflate matches two-pass BundleDeflate + ApkSigner byte-for-byte. */
  private static void bundleStreamSign(Path tmp) throws Exception {
    Path dir = Files.createDirectories(tmp.resolve("bss"));
    Path ks = createDebugKeystore(dir.resolve("debug.keystore"));
    check(ks != null, "keytool must be present in java.home/bin to run bundleStreamSign");
    if (ks == null) return;
    ApkSigner.SignerConfig signer = Apk.signer(ks.toString(), "android", "androiddebugkey", "android");
    KeyStore keyStore = KeyStore.getInstance(ks.toFile(), "android".toCharArray());
    byte[] certDer = keyStore.getCertificate("androiddebugkey").getEncoded();

    byte[] randomSo = new byte[64 * 1024];
    new Random(123).nextBytes(randomSo);
    byte[] dexBytes = "dex-payload-".repeat(1500).getBytes(StandardCharsets.UTF_8);
    byte[] preDeflated = "already-deflated-entry-".repeat(200).getBytes(StandardCharsets.UTF_8);

    // 1. Rich synthetic .aab: directories, empty file, random native lib, nested paths, UTF-8 names, already-deflated entry, DOS time ordering.
    Path richStored = dir.resolve("rich-stored.aab");
    writeStoredBundle(richStored, List.of(
        new AabSpec("BundleConfig.pb", new byte[] {1, 2, 3}, 1650000000000L, false),
        new AabSpec("base/", new byte[0], 1750000000000L, true), // newest overall, but skipped by ApkSigner
        new AabSpec("base/empty.txt", new byte[0], 1660000000000L, false),
        new AabSpec("base/dex/classes.dex", dexBytes, 1710000000000L, false), // newest kept entry
        new AabSpec("base/lib/arm64-v8a/libapp.so", randomSo, 1690000000000L, false),
        new AabSpec("base/assets/nested/café-日本語-🚀.txt", "utf8".getBytes(StandardCharsets.UTF_8), 1680000000000L, false),
        new AabSpec("base/res/predeflated.bin", preDeflated, 1700000000000L, true),
        new AabSpec("BUNDLE-METADATA/com.android.tools.build.libraries/dependencies.pb", new byte[] {9, 8}, 1670000000000L, false)));
    assertStreamSignMatchesTwoPass("rich-sdk24", dir, richStored, signer, 24, certDer, true);
    assertStreamSignMatchesTwoPass("rich-sdk16", dir, richStored, signer, 16, certDer, true);

    // 2. Archive containing pre-existing MANIFEST.MF (INSPECT_ONLY) and stale signature entries (SKIP / OUTPUT_BY_ENGINE).
    Path metaInfStored = dir.resolve("metainf-stored.aab");
    writeStoredBundle(metaInfStored, List.of(
        new AabSpec("META-INF/MANIFEST.MF", "Manifest-Version: 1.0\r\nBuilt-By: test\r\n\r\n".getBytes(StandardCharsets.UTF_8), 1740000000000L, false),
        new AabSpec("META-INF/OTHER.SF", "old-sf".getBytes(StandardCharsets.UTF_8), 1740000000000L, false),
        new AabSpec("META-INF/ANDROIDD.SF", "stale-androidd".getBytes(StandardCharsets.UTF_8), 1740000000000L, false),
        new AabSpec("base/manifest/AndroidManifest.xml", "<manifest/>".getBytes(StandardCharsets.UTF_8), 1700000000000L, false)));
    assertStreamSignMatchesTwoPass("metainf", dir, metaInfStored, signer, 24, certDer, true);
    try (ZipFile zf = new ZipFile(dir.resolve("metainf-stream-signed.aab").toFile())) {
      check(zf.getEntry("META-INF/OTHER.SF") == null, "META-INF/OTHER.SF should be stripped");
      String manifestText = new String(zf.getInputStream(zf.getEntry("META-INF/MANIFEST.MF")).readAllBytes(), StandardCharsets.UTF_8);
      check(manifestText.contains("Built-By: test"), "META-INF/MANIFEST.MF main attributes preserved via INSPECT_ONLY: " + manifestText);
    }

    // Special apksig entries (pinlist.meta, stamp-cert-sha256) are skipped cleanly and excluded from the signed bundle.
    Path specialStored = dir.resolve("special-stored.aab");
    writeStoredBundle(specialStored, List.of(
        new AabSpec("pinlist.meta", new byte[] {1, 2, 3, 4}, 1740000000000L, false),
        new AabSpec("stamp-cert-sha256", new byte[32], 1740000000000L, false),
        new AabSpec("base/manifest/AndroidManifest.xml", "<manifest/>".getBytes(StandardCharsets.UTF_8), 1700000000000L, false)));
    Path specialSigned = dir.resolve("special-stream-signed.aab");
    Bundle.deflate(specialStored, specialSigned, signer, 24);
    try (ZipFile zf = new ZipFile(specialSigned.toFile())) {
      check(zf.getEntry("pinlist.meta") == null, "pinlist.meta should be skipped");
      check(zf.getEntry("stamp-cert-sha256") == null, "stamp-cert-sha256 should be skipped");
      check(zf.getEntry("base/manifest/AndroidManifest.xml") != null, "regular entry kept when special entries skipped");
    }
    ApkVerifier.Result specialVr = new ApkVerifier.Builder(specialSigned.toFile())
        .setMinCheckedPlatformVersion(24)
        .setMaxCheckedPlatformVersion(24)
        .build()
        .verify();
    check(specialVr.isVerified() && specialVr.isVerifiedUsingV1Scheme() && specialVr.getErrors().isEmpty(),
        "special-entries-skipped bundle verifies: " + specialVr.getErrors());

    // 3. Empty / directory-only archive (exercises DOS timestamp 14881 / 0 fallback).
    Path emptyStored = dir.resolve("empty-stored.aab");
    writeStoredBundle(emptyStored, List.of(new AabSpec("base/", new byte[0], 1750000000000L, true)));
    assertStreamSignMatchesTwoPass("empty-dir", dir, emptyStored, signer, 24, null, false);

    // 4. Zip64 guards when signature entries push entry count to 0xffff (65532 + 3 = 65535 fails, 65531 + 3 = 65534 succeeds) or offset to maxOffset.
    Path maxValidEntries = dir.resolve("max-valid-entries.aab");
    List<AabSpec> maxValidSpecs = new ArrayList<>(65531);
    for (int i = 0; i < 65531; i++) {
      maxValidSpecs.add(new AabSpec("e" + i, new byte[0], 1700000000000L, false));
    }
    writeStoredBundle(maxValidEntries, maxValidSpecs);
    Path maxValidOut = dir.resolve("max-valid-out.aab");
    Bundle.deflate(maxValidEntries, maxValidOut, signer, 24);
    try (ZipArchive.ZipIn maxValidIn = new ZipArchive.ZipIn(maxValidOut)) {
      check(maxValidIn.entries.size() == 65534, "65531 entries + 3 signature entries = 65534 succeeds (got " + maxValidIn.entries.size() + ")");
    }

    Path exactLimitEntries = dir.resolve("exact-limit-entries.aab");
    List<AabSpec> exactLimitSpecs = new ArrayList<>(65532);
    for (int i = 0; i < 65532; i++) {
      exactLimitSpecs.add(new AabSpec("e" + i, new byte[0], 1700000000000L, false));
    }
    writeStoredBundle(exactLimitEntries, exactLimitSpecs);
    Path exactLimitOut = dir.resolve("exact-limit-out.aab");
    try {
      Bundle.deflate(exactLimitEntries, exactLimitOut, signer, 24);
      check(false, "65532 entries + 3 signature entries = 65535 should trip 0xffff zip64 guard");
    } catch (java.io.IOException expected) {
      check(expected.getMessage() != null && expected.getMessage().toLowerCase().contains("zip64") && !Files.exists(exactLimitOut),
          "zip64 entry count guard on 65532 + 3 entries: " + expected.getMessage());
    }

    // Duplicate entry name is rejected cleanly and removes output.
    Path dupStored = dir.resolve("dup-stored.aab");
    writeStoredBundle(dupStored, List.of(
        new AabSpec("dup_a.txt", "one".getBytes(StandardCharsets.UTF_8), 1700000000000L, false),
        new AabSpec("dup_b.txt", "two".getBytes(StandardCharsets.UTF_8), 1700000000000L, false)));
    byte[] dupBytes = new String(Files.readAllBytes(dupStored), StandardCharsets.ISO_8859_1)
        .replace("dup_b.txt", "dup_a.txt")
        .getBytes(StandardCharsets.ISO_8859_1);
    Files.write(dupStored, dupBytes);
    Path dupOut = dir.resolve("dup-out.aab");
    try {
      Bundle.deflate(dupStored, dupOut, signer, 24);
      check(false, "duplicate entry name should fail");
    } catch (java.io.IOException expected) {
      check(expected.getMessage() != null && expected.getMessage().contains("Multiple ZIP entries with the same name: dup_a.txt")
              && !Files.exists(dupOut),
          "duplicate entry rejected and output removed: " + expected.getMessage());
    }

    // Use exact offset just past the bundle entries so the 1st signature entry trips maxOffset.
    try (ZipArchive.ZipIn in = new ZipArchive.ZipIn(dir.resolve("rich-sdk24-twopass-unsigned.aab"))) {
      ZipArchive.Entry last = in.entries.get(in.entries.size() - 1);
      long justAfterEntries = in.dataOffset(last) + last.csize + 16;
      Path offsetFailOut = dir.resolve("offset-fail.aab");
      try {
        Bundle.deflate(richStored, offsetFailOut, signer, 24, justAfterEntries);
        check(false, "signature entry exceeding maxOffset should trip zip64 guard");
      } catch (java.io.IOException expected) {
        check(expected.getMessage() != null && expected.getMessage().toLowerCase().contains("zip64") && !Files.exists(offsetFailOut),
            "zip64 maxOffset guard on signature entries: " + expected.getMessage());
      }
    }

    // 5. Concurrent stream-signing across multiple threads (models concurrent #782 RdfBundle worker requests).
    byte[] expectedRich = Files.readAllBytes(dir.resolve("rich-sdk24-twopass-signed.aab"));
    int threads = 6;
    ExecutorService pool = Executors.newFixedThreadPool(threads);
    try {
      CountDownLatch start = new CountDownLatch(1);
      List<Future<byte[]>> results = new ArrayList<>();
      for (int i = 0; i < threads; i++) {
        final int idx = i;
        results.add(pool.submit(() -> {
          start.await(5, TimeUnit.SECONDS);
          Path out = dir.resolve("concurrent-" + idx + ".aab");
          Bundle.deflate(richStored, out, signer, 24);
          return Files.readAllBytes(out);
        }));
      }
      start.countDown();
      for (int i = 0; i < threads; i++) {
        check(Arrays.equals(expectedRich, results.get(i).get(30, TimeUnit.SECONDS)),
            "concurrent stream-sign #" + i + " differs from two-pass bytes");
      }
    } finally {
      pool.shutdownNow();
    }
  }

  /** Stress-tests concurrent access to static caches (`SIGNERS`, `PLATFORM`) and `serveWorker` JSON protocol. */
  private static void multiplexWorkerAndCaches(Path tmp) throws Exception {
    Path mw = Files.createDirectories(tmp.resolve("mw"));
    // 1. Concurrent `AndroidTool.serveWorker` round-trip with real subcommands + error isolation.
    Path f1 = Files.writeString(mw.resolve("a.txt"), "alpha");
    Path f2 = Files.writeString(mw.resolve("b.txt"), "beta");
    Path zip1 = mw.resolve("one.zip");
    Path zip2 = mw.resolve("two.zip");
    Path apk1 = mw.resolve("one.apk");
    Path apk2 = mw.resolve("two.apk");
    Gson gson = new Gson();
    List<List<String>> reqArgs = List.of(
        List.of("zip", "--out", zip1.toString(), "assets/a.txt=" + f1),
        List.of("zip", "--out", zip2.toString(), "assets/b.txt=" + f2),
        List.of("no-such-subcommand"),
        List.of("pack", "--unsigned", "--out", apk1.toString(), "--stored-entry", "assets/a.txt=" + f1),
        List.of("pack", "--unsigned", "--out", apk2.toString(), "--stored-entry", "assets/b.txt=" + f2));
    StringBuilder lines = new StringBuilder();
    for (int i = 0; i < reqArgs.size(); i++) {
      JsonObject req = new JsonObject();
      JsonArray arr = new JsonArray();
      for (String arg : reqArgs.get(i)) arr.add(arg);
      req.add("arguments", arr);
      if (i < reqArgs.size() - 1) req.addProperty("requestId", i + 1); // last omits requestId (singleplex fallback)
      lines.append(gson.toJson(req)).append('\n');
    }
    ByteArrayOutputStream outBuf = new ByteArrayOutputStream();
    ByteArrayOutputStream errBuf = new ByteArrayOutputStream();
    AndroidTool.serveWorker(
        new BufferedReader(new StringReader(lines.toString())),
        new PrintStream(outBuf, true, StandardCharsets.UTF_8),
        new PrintStream(errBuf, true, StandardCharsets.UTF_8));
    Map<Integer, JsonObject> responses = new ConcurrentHashMap<>();
    int singleplexCount = 0;
    for (String line : outBuf.toString(StandardCharsets.UTF_8).split("\n")) {
      if (line.isBlank()) continue;
      JsonObject resp = JsonParser.parseString(line).getAsJsonObject();
      if (resp.has("requestId")) {
        responses.put(resp.get("requestId").getAsInt(), resp);
      } else {
        singleplexCount++;
        responses.put(999, resp);
      }
    }
    check(responses.size() == 5 && singleplexCount == 1, "expected 4 multiplexed + 1 singleplex responses: " + responses);
    check(responses.get(1).get("exitCode").getAsInt() == 0 && names(zip1).equals(List.of("assets/a.txt")), "zip1 worker ok");
    check(responses.get(2).get("exitCode").getAsInt() == 0 && names(zip2).equals(List.of("assets/b.txt")), "zip2 worker ok");
    check(responses.get(3).get("exitCode").getAsInt() == 2
        && responses.get(3).get("output").getAsString().contains("unknown command no-such-subcommand"),
        "unknown command propagates exitCode=2 and output: " + responses.get(3));
    check(responses.get(4).get("exitCode").getAsInt() == 0 && names(apk1).equals(List.of("assets/a.txt")), "pack1 worker ok");
    check(responses.get(999).get("exitCode").getAsInt() == 0 && names(apk2).equals(List.of("assets/b.txt")), "singleplex pack2 ok");

    // 2. Concurrent `Resources.symbols` / `PLATFORM` cache stress test.
    Path androidJar = stubAndroidJar(mw.resolve("android.jar"));
    Path resDir = Files.createDirectories(mw.resolve("res/values"));
    Path resXml = Files.writeString(resDir.resolve("s.xml"), "<resources><string name=\"k\">v</string></resources>");
    int threads = 8;
    ExecutorService pool = Executors.newFixedThreadPool(threads);
    try {
      CountDownLatch start = new CountDownLatch(1);
      List<Future<Void>> futures = new ArrayList<>();
      for (int i = 0; i < threads; i++) {
        final int idx = i;
        futures.add(pool.submit(() -> {
          start.await(5, TimeUnit.SECONDS);
          Path rdef = mw.resolve("R-def-" + idx + ".txt");
          ByteArrayOutputStream rErr = new ByteArrayOutputStream();
          Resources.symbols(List.of("--package", "dev.rdf.t" + idx, "--android-jar", androidJar.toString(),
              "--out", rdef.toString(), resXml.toString()), new PrintStream(rErr, true, StandardCharsets.UTF_8));
          check(Files.readString(rdef).contains("string k"), "concurrent symbols failed for " + idx);
          return null;
        }));
      }
      start.countDown();
      for (Future<Void> f : futures) f.get(30, TimeUnit.SECONDS);

      // 3. Concurrent `Apk.signer` / `SIGNERS` cache stress test.
      Path ks = createDebugKeystore(mw.resolve("test.keystore"));
      if (ks != null) {
        CountDownLatch startSign = new CountDownLatch(1);
        List<Future<com.android.apksig.ApkSigner.SignerConfig>> signers = new ArrayList<>();
        for (int i = 0; i < threads; i++) {
          signers.add(pool.submit(() -> {
            startSign.await(5, TimeUnit.SECONDS);
            return Apk.signer(ks.toString(), "android", "androiddebugkey", "android");
          }));
        }
        startSign.countDown();
        com.android.apksig.ApkSigner.SignerConfig first = signers.get(0).get(30, TimeUnit.SECONDS);
        for (Future<com.android.apksig.ApkSigner.SignerConfig> f : signers) {
          check(f.get(30, TimeUnit.SECONDS) == first, "SIGNERS cache returned distinct instances under contention");
        }
      }
    } finally {
      pool.shutdownNow();
    }

    // 4. `Apk.nativeSymbols` captures failing `objcopy` stdout/stderr instead of inheriting stdio.
    if (!System.getProperty("os.name").toLowerCase().contains("win")) {
      Path raw = Files.writeString(mw.resolve("libfoo.so"), "unstripped-bytes");
      Path stripped = Files.writeString(mw.resolve("stripped.so"), "small");
      Path badObjcopy = script(mw, "objcopy_bad", "echo 'objcopy stdout leak'; echo 'objcopy stderr detail' >&2; exit 1");
      ByteArrayOutputStream symErr = new ByteArrayOutputStream();
      int rc = Apk.nativeSymbols(List.of("--objcopy", badObjcopy.toString(), "--level", "symbol_table",
          "--out", mw.resolve("sym.zip").toString(), "arm64-v8a=" + raw + "=" + stripped),
          new PrintStream(symErr, true, StandardCharsets.UTF_8));
      String errText = symErr.toString(StandardCharsets.UTF_8);
      check(rc == 1 && errText.contains("objcopy stdout leak") && errText.contains("objcopy stderr detail"),
          "nativeSymbols must capture objcopy output into err: " + errText);
    }
  }

  public static void main(String[] args) throws Exception {
    String verbose = args.length == 2 && args[0].equals("--verbose-synthetic-names") ? args[1] : null;
    Path tmp = Files.createTempDirectory("tools-test");
    optionalSetters(verbose);
    resourceParser(tmp);
    packagingPatterns();
    javaResources(tmp);
    resourceDirectories(tmp);
    dexing(tmp);
    strip(tmp);
    nativeAssets(tmp);
    storedPayload(tmp);
    bundleDeflate(tmp);
    bundleStreamSign(tmp);
    multiplexWorkerAndCaches(tmp);
    if (!failures.isEmpty()) {
      for (String f : failures) System.err.println("FAIL: " + f);
      System.exit(1);
    }
    System.out.println("ok");
  }
}
