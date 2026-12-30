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
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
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
import java.util.Objects;
import java.util.Random;
import java.util.TreeSet;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;
import java.util.stream.Stream;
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

    if (System.getProperty("os.name").toLowerCase().contains("win")) return;
    // `aapt2 compile --legacy -o dir files...`, with the length a Windows command line can have.
    Path aapt2 = script(tmp, "aapt2_short", "[ $(echo \"$0 $*\" | wc -c) -lt 32767 ] || { echo 'too long'; exit 1; }\n"
        + "dir=$4; shift 4; for f; do : > \"$dir/drawable_${f##*/}.flat\"; done");
    List<String> many = new ArrayList<>(List.of("--out", out.toString(), "--aapt2", aapt2.toString()));
    for (int i = 0; i < 600; i++) many.add(tmp.resolve("rc/main/res/drawable/" + "image_".repeat(12) + i + ".png").toString());
    code = Resources.rescompile(many, new PrintStream(err));
    check(code == 0 && names(out).size() == 600, "a library with many images is compiled in several short commands: " + err);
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
    Path sealed = tmp.resolve("sealed.so");
    Apk.stripLibrary(script(tmp, "strip_sealed", "cp \"$4\" \"$3\"; chmod 444 \"$3\"").toString(), lib, sealed, new PrintStream(err));
    check(Files.isWritable(sealed), "Windows can delete the stripped copy of a read-only library");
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

  private static void packagingSettings(Path tmp) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("win")) return;
    Path lib = tmp.resolve("libkeep.so");
    byte[] rawBytes = new byte[] {
      0x7f, 'E', 'L', 'F', 2, 1, 1, 0,
      0, 0, 0, 0, 0, 0, 0, 0,
      3, 0, (byte) 183, 0, 1, 0, 0, 0,
    };
    Files.write(lib, rawBytes);
    Path failStrip = script(tmp, "strip_must_not_run", "echo 'strip must not run' >&2; exit 1");
    Path outDir = Files.createDirectories(tmp.resolve("out"));
    Path keptOut = outDir.resolve("libkeep.so");
    ByteArrayOutputStream err = new ByteArrayOutputStream();
    int stripCode = Apk.strip(
        List.of("--strip", failStrip.toString(), "--entry", "lib/arm64-v8a/libkeep.so",
            "--keep-debug-symbols", "**/libkeep.so", "--out", keptOut.toString(), lib.toString()),
        new PrintStream(err));
    check(stripCode == 0 && Arrays.equals(Files.readAllBytes(keptOut), rawBytes),
        "keepDebugSymbols skips llvm-strip and keeps exact input bytes");

    Path symStrippedDir = Files.createDirectories(tmp.resolve("sym_stripped"));
    Path strippedSmaller = Files.write(
        symStrippedDir.resolve("libkeep.so"),
        new byte[] {1, 2, 3, 4, 5, 6, 7, 8});
    Path symbolsZip = tmp.resolve("kept_symbols.zip");
    int symCode = Apk.nativeSymbols(
        List.of("--objcopy", failStrip.toString(), "--level", "symbol_table",
            "--keep-debug-symbols", "**/libkeep.so", "--out", symbolsZip.toString(),
            "arm64-v8a=" + lib + "=" + strippedSmaller),
        new PrintStream(err));
    check(symCode == 0 && names(symbolsZip).isEmpty(),
        "keepDebugSymbols writes no symbol file in symbols.zip even when sizes differ");

    Path nativeSrc = Files.createDirectories(tmp.resolve("native_src"));
    Files.write(nativeSrc.resolve("libkeep.so"), rawBytes);
    Path nativePart = tmp.resolve("native_part.zip");
    Path nativeSymbolsOut = tmp.resolve("native_part_symbols.zip");
    int nativeDirCode = Apk.nativeDir(
        List.of("--abi", "arm64-v8a", "--strip", failStrip.toString(),
            "--objcopy", failStrip.toString(), "--level", "symbol_table",
            "--keep-debug-symbols", "**/libkeep.so",
            "--out", nativePart.toString(), "--symbols-out", nativeSymbolsOut.toString(),
            nativeSrc.toString()),
        new PrintStream(err));
    check(nativeDirCode == 0 && names(nativeSymbolsOut).isEmpty(),
        "nativeDir keeps libkeep.so without running strip or emitting symbols");
    try (ZipFile z = new ZipFile(nativePart.toFile())) {
      byte[] packaged = z.getInputStream(z.getEntry("lib/arm64-v8a/libkeep.so")).readAllBytes();
      check(Arrays.equals(packaged, rawBytes), "nativeDir packages exact unstripped bytes");
    }

    Path srcDir = Files.createDirectories(tmp.resolve("zip_assets"));
    Files.write(srcDir.resolve("x.model"), "model-payload-to-store-or-deflate-0123456789".repeat(4).getBytes(StandardCharsets.UTF_8));
    Files.write(srcDir.resolve("x.bin"), "bin-payload-to-store-or-deflate-0123456789".repeat(4).getBytes(StandardCharsets.UTF_8));
    Path zipModel = tmp.resolve("part_model.zip");
    Apk.zip(List.of("--release", "--no-compress=model", "--out", zipModel.toString(), "assets=" + srcDir));
    try (ZipFile z = new ZipFile(zipModel.toFile())) {
      check(z.getEntry("assets/x.model").getMethod() == ZipEntry.STORED,
          "noCompress=model stores assets/x.model");
      check(z.getEntry("assets/x.bin").getMethod() == ZipEntry.DEFLATED,
          "noCompress=model still deflates assets/x.bin");
    }
    Path zipAll = tmp.resolve("part_all.zip");
    Apk.zip(List.of("--release", "--no-compress=", "--out", zipAll.toString(), "assets=" + srcDir));
    try (ZipFile z = new ZipFile(zipAll.toFile())) {
      check(z.getEntry("assets/x.bin").getMethod() == ZipEntry.STORED,
          "noCompress empty string stores every asset");
    }

    Path javaResJar = tmp.resolve("java_res.jar");
    try (ZipOutputStream jos = new ZipOutputStream(Files.newOutputStream(javaResJar))) {
      jos.putNextEntry(new ZipEntry("META-INF/data.txt"));
      jos.write("deflated-java-resource-payload-0123456789".repeat(4).getBytes(StandardCharsets.UTF_8));
      jos.closeEntry();
      for (String name : List.of("res/x.png", "res/x.supermodel")) {
        jos.putNextEntry(new ZipEntry(name));
        jos.write("deflated-java-resource-payload-0123456789".repeat(4).getBytes(StandardCharsets.UTF_8));
        jos.closeEntry();
      }
    }
    Path packedModel = tmp.resolve("packed_model.apk");
    Apk.pack(List.of("--unsigned", "--release", "--no-compress=model", "--out", packedModel.toString(),
        "--zip", zipModel.toString(), "--java-res", javaResJar.toString()));
    try (ZipFile z = new ZipFile(packedModel.toFile())) {
      check(z.getEntry("assets/x.model").getMethod() == ZipEntry.STORED,
          "Apk.pack --no-compress=model keeps assets/x.model STORED");
      check(z.getEntry("assets/x.bin").getMethod() == ZipEntry.DEFLATED,
          "Apk.pack --no-compress=model keeps assets/x.bin DEFLATED");
      check(z.getEntry("META-INF/data.txt").getMethod() == ZipEntry.DEFLATED,
          "Apk.pack --no-compress=model keeps deflated java resource DEFLATED");
      check(z.getEntry("res/x.png").getMethod() == ZipEntry.STORED,
          "Apk.pack stores a java resource that AGP never compresses");
      check(z.getEntry("res/x.supermodel").getMethod() == ZipEntry.STORED,
          "Apk.pack --no-compress=model stores java resource res/x.supermodel");
    }
    Path packedAll = tmp.resolve("packed_all.apk");
    Apk.pack(List.of("--unsigned", "--release", "--no-compress=", "--out", packedAll.toString(),
        "--zip", zipModel.toString(), "--java-res", javaResJar.toString()));
    try (ZipFile z = new ZipFile(packedAll.toFile())) {
      check(z.getEntry("assets/x.bin").getMethod() == ZipEntry.STORED,
          "Apk.pack --no-compress= stores assets/x.bin");
      check(z.getEntry("META-INF/data.txt").getMethod() == ZipEntry.STORED,
          "Apk.pack --no-compress= stores deflated java resource META-INF/data.txt");
    }
  }

  private static byte[] arm64ElfBytes(String tag) {
    byte[] tagBytes = tag.getBytes(StandardCharsets.UTF_8);
    byte[] b = new byte[64 + tagBytes.length];
    b[0] = 0x7f;
    b[1] = 'E';
    b[2] = 'L';
    b[3] = 'F';
    b[4] = 2; // ELF64
    b[5] = 1; // little endian
    b[6] = 1;
    b[18] = (byte) 0xB7; // EM_AARCH64 = 183
    b[19] = 0;
    System.arraycopy(tagBytes, 0, b, 64, tagBytes.length);
    return b;
  }

  private static void nativeDirAndJniPickFirsts(Path tmp) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("win")) return;
    Path d1 = Files.createDirectories(tmp.resolve("nd/d1"));
    Path d2 = Files.createDirectories(tmp.resolve("nd/d2"));
    byte[] stl = arm64ElfBytes("libc++-shared");
    Files.write(d1.resolve("libc++_shared.so"), stl);
    Files.write(d2.resolve("libc++_shared.so"), stl);
    Files.write(d1.resolve("libappnative.so"), arm64ElfBytes("app"));
    Files.write(d2.resolve("libplugin.so"), arm64ElfBytes("plugin"));

    // Simulate llvm-strip appending a byte so stripped output differs in size from input (required for addSymbols).
    Path fakeStrip = script(tmp, "and_strip", "cp \"$4\" \"$3\"; printf '!' >> \"$3\"");
    Path fakeObjcopy = script(tmp, "and_objcopy", "cp \"$2\" \"$3\"");

    // Two CMake dirs with identical libc++_shared.so package it once cleanly.
    Path outZip = tmp.resolve("nd/cmake.zip");
    Path outSyms = tmp.resolve("nd/cmake_syms.zip");
    ByteArrayOutputStream err = new ByteArrayOutputStream();
    int rc = Apk.nativeDir(List.of(
        "--abi", "arm64-v8a",
        "--strip", fakeStrip.toString(),
        "--objcopy", fakeObjcopy.toString(),
        "--level", "symbol_table",
        "--symbols-out", outSyms.toString(),
        "--out", outZip.toString(),
        d1.toString(), d2.toString()), new PrintStream(err));
    check(rc == 0, "identical libc++_shared.so across two CMake dirs succeeds: " + err);
    List<String> zipNames = names(outZip);
    check(zipNames.equals(List.of(
        "lib/arm64-v8a/libappnative.so",
        "lib/arm64-v8a/libc++_shared.so",
        "lib/arm64-v8a/libplugin.so")), "libc++_shared.so packaged once: " + zipNames);
    List<String> symNames = names(outSyms);
    check(symNames.equals(List.of(
        "arm64-v8a/libappnative.so.sym",
        "arm64-v8a/libc++_shared.so.sym",
        "arm64-v8a/libplugin.so.sym")), "symbol files extracted and libc++_shared.so.sym written once: " + symNames);
    try (ZipFile z = new ZipFile(outZip.toFile())) {
      byte[] kept = z.getInputStream(z.getEntry("lib/arm64-v8a/libappnative.so")).readAllBytes();
      check(java.util.Arrays.equals(kept, arm64ElfBytes("app!")), "packaged library is stripped");
    }

    // Different .so with same name across two dirs fails naming both origins without --jni-pick-first and succeeds with it.
    Files.write(d1.resolve("liboverlap.so"), arm64ElfBytes("from-d1"));
    Files.write(d2.resolve("liboverlap.so"), arm64ElfBytes("from-d2"));
    ByteArrayOutputStream dupErr = new ByteArrayOutputStream();
    int failRc = Apk.nativeDir(List.of(
        "--abi", "arm64-v8a",
        "--strip", fakeStrip.toString(),
        "--out", tmp.resolve("nd/fail.zip").toString(),
        d1.toString(), d2.toString()), new PrintStream(dupErr));
    String dupMsg = dupErr.toString(StandardCharsets.UTF_8);
    check(failRc == 1
            && dupMsg.contains(d1.resolve("liboverlap.so").toString())
            && dupMsg.contains(d2.resolve("liboverlap.so").toString()),
        "different overlapping .so names both origins without pickFirsts: " + dupMsg);

    Path pfZip = tmp.resolve("nd/pf.zip");
    ByteArrayOutputStream pfErr = new ByteArrayOutputStream();
    int pfRc = Apk.nativeDir(List.of(
        "--abi", "arm64-v8a",
        "--strip", fakeStrip.toString(),
        "--jni-pick-first", "lib/arm64-v8a/liboverlap.so",
        "--out", pfZip.toString(),
        d1.toString(), d2.toString()), new PrintStream(pfErr));
    check(pfRc == 0, "overlapping .so succeeds with --jni-pick-first: " + pfErr);
    try (ZipFile z = new ZipFile(pfZip.toFile())) {
      byte[] kept = z.getInputStream(z.getEntry("lib/arm64-v8a/liboverlap.so")).readAllBytes();
      check(java.util.Arrays.equals(kept, arm64ElfBytes("from-d1!")), "first dir wins with pickFirsts");
    }

    // Apk.pack: Maven AAR (--native) + CMake zip (--zip) collision fails naming both origins unless jni-pick-first matches (AAR wins).
    Path aarSo = Files.createDirectories(tmp.resolve("nd/aar")).resolve("liboverlap.so");
    Files.write(aarSo, arm64ElfBytes("from-aar"));
    try {
      Apk.pack(List.of(
          "--unsigned",
          "--out", tmp.resolve("nd/collision.apk").toString(),
          "--native", "arm64-v8a=" + aarSo,
          "--zip", pfZip.toString()));
      check(false, "Maven AAR vs CMake zip collision without pickFirsts must fail");
    } catch (java.io.IOException expected) {
      String msg = expected.getMessage();
      check(msg.contains("pickFirsts")
              && msg.contains(aarSo.toString())
              && msg.contains(pfZip.toString()),
          "collision names both origins and asks for pickFirsts: " + msg);
    }

    Path pickedApk = tmp.resolve("nd/picked.apk");
    Apk.pack(List.of(
        "--unsigned",
        "--out", pickedApk.toString(),
        "--native", "arm64-v8a=" + aarSo,
        "--jni-pick-first", "lib/arm64-v8a/liboverlap.so",
        "--zip", pfZip.toString()));
    try (ZipFile z = new ZipFile(pickedApk.toFile())) {
      byte[] kept = z.getInputStream(z.getEntry("lib/arm64-v8a/liboverlap.so")).readAllBytes();
      check(java.util.Arrays.equals(kept, arm64ElfBytes("from-aar")), "Maven AAR wins on jniLibs.pickFirsts");
    }

    // Glob --jni-pick-first (`**/libc++_shared.so`) resolves distinct libc++_shared.so across two zips cleanly.
    Path stlZip1 = tmp.resolve("nd/stl1.zip");
    Path stlZip2 = tmp.resolve("nd/stl2.zip");
    writeZipBytes(stlZip1, Map.of("lib/arm64-v8a/libc++_shared.so", arm64ElfBytes("stl-1")));
    writeZipBytes(stlZip2, Map.of("lib/arm64-v8a/libc++_shared.so", arm64ElfBytes("stl-2")));
    Path globApk = tmp.resolve("nd/glob.apk");
    Apk.pack(List.of(
        "--unsigned",
        "--out", globApk.toString(),
        "--jni-pick-first", "**/libc++_shared.so",
        "--zip", stlZip1.toString(),
        "--zip", stlZip2.toString()));
    try (ZipFile z = new ZipFile(globApk.toFile())) {
      byte[] kept = z.getInputStream(z.getEntry("lib/arm64-v8a/libc++_shared.so")).readAllBytes();
      check(java.util.Arrays.equals(kept, arm64ElfBytes("stl-1")), "glob **/libc++_shared.so picks first zip");
    }

    // Two distinct zip parts colliding without pickFirsts name both zip archives.
    try {
      Apk.pack(List.of(
          "--unsigned",
          "--out", tmp.resolve("nd/zip_collision.apk").toString(),
          "--zip", stlZip1.toString(),
          "--zip", stlZip2.toString()));
      check(false, "distinct zip .so collision without pickFirsts must fail");
    } catch (java.io.IOException expected) {
      String msg = expected.getMessage();
      check(msg.contains(stlZip1.toString()) && msg.contains(stlZip2.toString()),
          "zip collision names both archives: " + msg);
    }

    // Malformed lib/<name>.so zip entry (not lib/<abi>/<name>.so) is rejected cleanly.
    Path badLibZip = tmp.resolve("nd/bad_lib.zip");
    writeZipBytes(badLibZip, Map.of("lib/foo.so", arm64ElfBytes("bad")));
    try {
      Apk.pack(List.of(
          "--unsigned",
          "--out", tmp.resolve("nd/bad_lib.apk").toString(),
          "--zip", badLibZip.toString()));
      check(false, "malformed lib/foo.so entry must fail");
    } catch (java.io.IOException expected) {
      check(expected.getMessage().contains("lib/foo.so"), "rejects malformed lib/foo.so: " + expected.getMessage());
    }

    // Bundle debug symbol resolution rejects path traversal and absolute zip-slip entries.
    Path symRoot = tmp.resolve("nd/symbols");
    check(Bundle.resolveSymbolPath(symRoot, "arm64-v8a/libdemo.so.sym", "syms.zip").startsWith(symRoot),
        "valid symbol entry stays under symbols root");
    for (String bad : List.of("../escape.sym", "/abs/escape.sym")) {
      try {
        Bundle.resolveSymbolPath(symRoot, bad, "syms.zip");
        check(false, "zip-slip symbol entry must fail: " + bad);
      } catch (java.io.IOException expected) {
        check(expected.getMessage().contains(bad), "zip-slip rejection names entry: " + expected.getMessage());
      }
    }
  }

  private static void nativeDirKeepDebugSymbolsAndPickFirsts(Path tmp) throws Exception {
    if (System.getProperty("os.name").toLowerCase().contains("win")) return;
    Path d1 = Files.createDirectories(tmp.resolve("native_dir_keep/d1"));
    Path d2 = Files.createDirectories(tmp.resolve("native_dir_keep/d2"));
    byte[] keepFirst = arm64ElfBytes("keep-first");
    byte[] keepSecond = arm64ElfBytes("keep-second");
    Path failStrip = script(tmp, "keep_dup_strip_must_not_run", "echo 'strip must not run' >&2; exit 1");

    // Kept library with identical bytes in two dirs: stored once, unstripped, no symbols.
    Files.write(d1.resolve("libkeep.so"), keepFirst);
    Files.write(d2.resolve("libkeep.so"), keepFirst);
    Path sameZip = tmp.resolve("native_dir_keep/same.zip");
    Path sameSyms = tmp.resolve("native_dir_keep/same_syms.zip");
    ByteArrayOutputStream sameErr = new ByteArrayOutputStream();
    int sameRc = Apk.nativeDir(List.of(
        "--abi", "arm64-v8a",
        "--strip", failStrip.toString(),
        "--objcopy", failStrip.toString(),
        "--level", "symbol_table",
        "--keep-debug-symbols", "**/libkeep.so",
        "--symbols-out", sameSyms.toString(),
        "--out", sameZip.toString(),
        d1.toString(), d2.toString()), new PrintStream(sameErr));
    check(sameRc == 0, "identical kept library across two dirs succeeds: " + sameErr);
    check(names(sameZip).equals(List.of("lib/arm64-v8a/libkeep.so")),
        "identical kept library stored once: " + names(sameZip));
    check(names(sameSyms).isEmpty(), "identical kept library emits no symbols");
    try (ZipFile z = new ZipFile(sameZip.toFile())) {
      byte[] kept = z.getInputStream(z.getEntry("lib/arm64-v8a/libkeep.so")).readAllBytes();
      check(Arrays.equals(kept, keepFirst), "identical kept library keeps exact unstripped bytes");
    }

    // Kept library with different bytes and no --jni-pick-first: fails naming both origins and pickFirsts.
    Files.write(d2.resolve("libkeep.so"), keepSecond);
    ByteArrayOutputStream diffErr = new ByteArrayOutputStream();
    int diffRc = Apk.nativeDir(List.of(
        "--abi", "arm64-v8a",
        "--strip", failStrip.toString(),
        "--keep-debug-symbols", "**/libkeep.so",
        "--out", tmp.resolve("native_dir_keep/diff.zip").toString(),
        d1.toString(), d2.toString()), new PrintStream(diffErr));
    String diffMsg = diffErr.toString(StandardCharsets.UTF_8);
    check(diffRc == 1
            && diffMsg.contains("pickFirsts")
            && diffMsg.contains(d1.resolve("libkeep.so").toString())
            && diffMsg.contains(d2.resolve("libkeep.so").toString()),
        "different kept library without pickFirsts fails naming both origins and pickFirsts: " + diffMsg);

    // Kept library with different bytes and matching --jni-pick-first: first wins, unstripped, once, no symbols.
    Path pfZip = tmp.resolve("native_dir_keep/pf.zip");
    Path pfSyms = tmp.resolve("native_dir_keep/pf_syms.zip");
    ByteArrayOutputStream pfErr = new ByteArrayOutputStream();
    int pfRc = Apk.nativeDir(List.of(
        "--abi", "arm64-v8a",
        "--strip", failStrip.toString(),
        "--objcopy", failStrip.toString(),
        "--level", "symbol_table",
        "--keep-debug-symbols", "**/libkeep.so",
        "--jni-pick-first", "lib/arm64-v8a/libkeep.so",
        "--symbols-out", pfSyms.toString(),
        "--out", pfZip.toString(),
        d1.toString(), d2.toString()), new PrintStream(pfErr));
    check(pfRc == 0, "different kept library with --jni-pick-first succeeds: " + pfErr);
    check(names(pfZip).equals(List.of("lib/arm64-v8a/libkeep.so")),
        "kept library with --jni-pick-first stored once: " + names(pfZip));
    check(names(pfSyms).isEmpty(), "kept library with --jni-pick-first emits no symbols");
    try (ZipFile z = new ZipFile(pfZip.toFile())) {
      byte[] kept = z.getInputStream(z.getEntry("lib/arm64-v8a/libkeep.so")).readAllBytes();
      check(Arrays.equals(kept, keepFirst), "kept library with --jni-pick-first keeps first unstripped bytes");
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

  /** One class with a lambda, as bytecode: triggers per-library global synthetics in D8. */
  private static byte[] lambdaClass() {
    org.objectweb.asm.ClassWriter w = new org.objectweb.asm.ClassWriter(org.objectweb.asm.ClassWriter.COMPUTE_FRAMES);
    w.visit(org.objectweb.asm.Opcodes.V11, org.objectweb.asm.Opcodes.ACC_PUBLIC, "p/LambdaUser", null, "java/lang/Object", null);
    org.objectweb.asm.MethodVisitor m = w.visitMethod(org.objectweb.asm.Opcodes.ACC_PUBLIC | org.objectweb.asm.Opcodes.ACC_STATIC, "run", "()Ljava/lang/Runnable;", null, null);
    m.visitCode();
    org.objectweb.asm.Handle bsm = new org.objectweb.asm.Handle(
        org.objectweb.asm.Opcodes.H_INVOKESTATIC,
        "java/lang/invoke/LambdaMetafactory",
        "metafactory",
        "(Ljava/lang/invoke/MethodHandles$Lookup;Ljava/lang/String;Ljava/lang/invoke/MethodType;Ljava/lang/invoke/MethodType;Ljava/lang/invoke/MethodHandle;Ljava/lang/invoke/MethodType;)Ljava/lang/invoke/CallSite;",
        false);
    org.objectweb.asm.Handle impl = new org.objectweb.asm.Handle(
        org.objectweb.asm.Opcodes.H_INVOKESTATIC,
        "p/LambdaUser",
        "lambda$run$0",
        "()V",
        false);
    m.visitInvokeDynamicInsn("run", "()Ljava/lang/Runnable;", bsm,
        org.objectweb.asm.Type.getMethodType("()V"), impl, org.objectweb.asm.Type.getMethodType("()V"));
    m.visitInsn(org.objectweb.asm.Opcodes.ARETURN);
    m.visitMaxs(0, 0);
    m.visitEnd();
    org.objectweb.asm.MethodVisitor l = w.visitMethod(org.objectweb.asm.Opcodes.ACC_PRIVATE | org.objectweb.asm.Opcodes.ACC_STATIC | org.objectweb.asm.Opcodes.ACC_SYNTHETIC, "lambda$run$0", "()V", null, null);
    l.visitCode();
    l.visitInsn(org.objectweb.asm.Opcodes.RETURN);
    l.visitMaxs(0, 0);
    l.visitEnd();
    w.visitEnd();
    return w.toByteArray();
  }

  private static List<String> dexClasses(byte[] dex) {
    ByteBuffer b = ByteBuffer.wrap(dex).order(ByteOrder.LITTLE_ENDIAN);
    int stringIdsOff = b.getInt(0x3c);
    int typeIdsOff = b.getInt(0x44);
    int classDefsSize = b.getInt(0x60);
    int classDefsOff = b.getInt(0x64);
    List<String> out = new ArrayList<>();
    for (int i = 0; i < classDefsSize; i++) {
      int type = b.getInt(classDefsOff + 32 * i);
      int off = b.getInt(stringIdsOff + 4 * b.getInt(typeIdsOff + 4 * type));
      while ((dex[off] & 0x80) != 0) off++;
      off++;
      int end = off;
      while (dex[end] != 0) end++;
      out.add(new String(dex, off, end - off, StandardCharsets.UTF_8));
    }
    return out;
  }

  private static void verifyPackedDexes(Path apk, byte[] expectedLastDex) throws Exception {
    List<String> dexEntries = new ArrayList<>();
    List<String> allClasses = new ArrayList<>();
    byte[] lastDex = null;
    try (ZipFile z = new ZipFile(apk.toFile())) {
      for (ZipEntry e : java.util.Collections.list(z.entries())) {
        if (e.getName().matches("classes\\d*\\.dex")) {
          dexEntries.add(e.getName());
          try (InputStream in = z.getInputStream(e)) {
            byte[] bytes = in.readAllBytes();
            lastDex = bytes;
            allClasses.addAll(dexClasses(bytes));
          }
        }
      }
    }
    check(dexEntries.equals(List.of("classes.dex", "classes2.dex")),
        "expected classes.dex then classes2.dex, got " + dexEntries);
    check(lastDex != null && Arrays.equals(lastDex, expectedLastDex),
        "global synthetics dex must be packaged as the last classesN.dex");
    TreeSet<String> unique = new TreeSet<>(allClasses);
    check(unique.size() == allClasses.size(),
        "packed APK defines " + (allClasses.size() - unique.size()) + " duplicate classes");
  }

  /** D8 through the tool, with the builder options of this pin's R8. */
  private static void dexing(Path tmp, String androidJar) throws Exception {
    Path jar = tmp.resolve("hello.jar");
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(jar))) {
      z.putNextEntry(new ZipEntry("p/Hello.class"));
      z.write(helloClass());
      z.closeEntry();
      z.putNextEntry(new ZipEntry("p/LambdaUser.class"));
      z.write(lambdaClass());
      z.closeEntry();
    }
    Path out = tmp.resolve("hello-dex.zip");
    Dexing.dex(List.of("--min-api", "24", "--output", out.toString(), "--globals", tmp.resolve("globals").toString(), jar.toString()), System.err);
    check(names(out).equals(List.of("classes.dex")), "D8 writes classes.dex: " + names(out));

    // Merge without per-library globals, then package alongside globals-dex.
    Path merged = tmp.resolve("merged-dex.zip");
    Dexing.merge(List.of("--min-api", "24", "--output", merged.toString(), out.toString()), System.err);

    Path gdDir = Files.createDirectories(tmp.resolve("globals-dex"));
    Path minJar = gdDir.resolve("min.jar");
    zip(minJar, "META-INF/MANIFEST.MF", "Manifest-Version: 1.0\n");
    Path minOut1 = gdDir.resolve("out/g1.dex");
    Path minOut2 = gdDir.resolve("out/g2.dex");
    check(AndroidTool.run(List.of("globals-dex", "--min-api", "24", "--lib", minJar.toString(), "--output", minOut1.toString()), System.err) == 0,
        "globals-dex fails on minimal jar");
    check(AndroidTool.run(List.of("globals-dex", "--min-api", "24", "--lib", minJar.toString(), "--output", minOut2.toString()), System.err) == 0,
        "globals-dex second run fails on minimal jar");
    byte[] minBytes1 = Files.readAllBytes(minOut1);
    byte[] minBytes2 = Files.readAllBytes(minOut2);
    check(minBytes1.length > 8 && minBytes1[0] == 'd' && minBytes1[1] == 'e' && minBytes1[2] == 'x' && minBytes1[3] == '\n',
        "globals-dex output is not a valid dex file");
    check(Arrays.equals(minBytes1, minBytes2), "globals-dex output is not deterministic");
    List<String> leftovers;
    try (Stream<Path> s = Files.list(minOut1.getParent())) {
      leftovers = s.map(p -> p.getFileName().toString()).sorted().toList();
    }
    check(leftovers.equals(List.of("g1.dex", "g2.dex")), "globals-dex left temp files: " + leftovers);
    List<String> minClasses = dexClasses(minBytes1);
    check(minClasses.contains("Lcom/android/tools/r8/RecordTag;"), "RecordTag missing from globals-dex: " + minClasses);
    check(minClasses.contains("Lcom/android/tools/r8/DesugarVarHandle;"), "DesugarVarHandle missing from globals-dex: " + minClasses);

    Path minApk = gdDir.resolve("min.apk");
    Apk.pack(List.of("--unsigned", "--out", minApk.toString(), "--dex", merged.toString(), "--dex", minOut1.toString()));
    verifyPackedDexes(minApk, minBytes1);

    if (androidJar != null) {
      Path realOut1 = gdDir.resolve("real/r1.dex");
      Path realOut2 = gdDir.resolve("real/r2.dex");
      check(AndroidTool.run(List.of("globals-dex", "--min-api", "24", "--lib", androidJar, "--output", realOut1.toString()), System.err) == 0,
          "globals-dex fails on android.jar");
      check(AndroidTool.run(List.of("globals-dex", "--min-api", "24", "--lib", androidJar, "--output", realOut2.toString()), System.err) == 0,
          "globals-dex second run fails on android.jar");
      byte[] realBytes1 = Files.readAllBytes(realOut1);
      byte[] realBytes2 = Files.readAllBytes(realOut2);
      check(Arrays.equals(realBytes1, realBytes2), "globals-dex against android.jar is not deterministic");
      List<String> realLeftovers;
      try (Stream<Path> s = Files.list(realOut1.getParent())) {
        realLeftovers = s.map(p -> p.getFileName().toString()).sorted().toList();
      }
      check(realLeftovers.equals(List.of("r1.dex", "r2.dex")), "globals-dex against android.jar left temp files: " + realLeftovers);
      List<String> realClasses = dexClasses(realBytes1);
      check(new TreeSet<>(realClasses).size() == realClasses.size(), "globals-dex defines duplicate classes");
      for (String expected : List.of(
          "Landroid/window/OnBackInvokedCallback;",
          "Landroid/window/OnBackAnimationCallback;",
          "Lcom/android/tools/r8/RecordTag;",
          "Lcom/android/tools/r8/annotations/LambdaMethod;",
          "Lcom/android/tools/r8/DesugarVarHandle;")) {
        check(realClasses.contains(expected), expected + " missing from android.jar globals-dex");
      }
      Path realApk = gdDir.resolve("real.apk");
      Apk.pack(List.of("--unsigned", "--dex-store", "--out", realApk.toString(), "--dex", merged.toString(), "--dex", realOut1.toString()));
      verifyPackedDexes(realApk, realBytes1);
    }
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

    // Passing direct NativeAssetsManifest.json file paths merges identically.
    List<String> fileArgs = new ArrayList<>(List.of("--out", tmp.resolve("merged_files.json").toString()));
    for (String t : targets) {
      fileArgs.add(tmp.resolve("na/" + t + "/NativeAssetsManifest.json").toString());
    }
    check(Apk.nativeAssets(fileArgs, new PrintStream(err)) == 0, "nativeassets files fails: " + err);
    check(Files.readString(tmp.resolve("merged_files.json")).equals(Files.readString(tmp.resolve("merged.json"))),
        "direct manifest files must merge identically to flutter_assets dirs");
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
    return stubAndroidJar(out, "text", 0x0101014f);
  }

  private static Path stubAndroidJar(Path out, String attr, int id) throws Exception {
    org.objectweb.asm.ClassWriter w = new org.objectweb.asm.ClassWriter(0);
    w.visit(org.objectweb.asm.Opcodes.V11, org.objectweb.asm.Opcodes.ACC_PUBLIC, "android/R$attr", null, "java/lang/Object", null);
    w.visitField(org.objectweb.asm.Opcodes.ACC_PUBLIC | org.objectweb.asm.Opcodes.ACC_STATIC | org.objectweb.asm.Opcodes.ACC_FINAL,
        attr, "I", null, id).visitEnd();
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
    return createDebugKeystore(ks, "PKCS12");
  }

  private static Path createDebugKeystore(Path ks, String type) throws Exception {
    String keytool = Path.of(System.getProperty("java.home"), "bin",
        System.getProperty("os.name").toLowerCase().contains("win") ? "keytool.exe" : "keytool").toString();
    if (!Files.isExecutable(Path.of(keytool))) return null;
    Process kp = new ProcessBuilder(keytool, "-genkeypair", "-v", "-keystore", ks.toString(),
        "-storetype", type, "-storepass", "android", "-alias", "androiddebugkey",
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

  private static final class SignSpec {
    final String name;
    final int minSdk;
    final List<String> flags;
    final String extraEntry;
    final boolean inPlace;

    SignSpec(String name, int minSdk, List<String> flags, String extraEntry, boolean inPlace) {
      this.name = name;
      this.minSdk = minSdk;
      this.flags = flags;
      this.extraEntry = extraEntry;
      this.inPlace = inPlace;
    }
  }

  /**
   * `pack` signs the APK where it is and gives the bytes of AGP's signer (the key is RSA), in every scheme it has without a JAR signature; the
   * signer itself takes over for a JAR signature (below API 24) and for an archive whose entries it would change.
   */
  private static void apkSignInPlace(Path tmp) throws Exception {
    Path dir = Files.createDirectories(tmp.resolve("asip"));
    Path ks = createDebugKeystore(dir.resolve("debug.keystore"));
    check(ks != null, "keytool must be present in java.home/bin to run apkSignInPlace");
    if (ks == null) return;
    ApkSigner.SignerConfig signer = Apk.signer(ks.toString(), "android", "androiddebugkey", "android");
    byte[] payload = new byte[3 * 1024 * 1024 + 17]; // more than one chunk of the digest
    new Random(7).nextBytes(payload);
    Path kernel = Files.write(dir.resolve("kernel_blob.bin"), payload);
    Path text = Files.writeString(dir.resolve("text"), "text\n".repeat(500)); // also a list of patterns to pin
    List<String> plain = List.of("--stored-entry", "assets/kernel_blob.bin=" + kernel, "--entry", "assets/café.txt=" + text);

    List<SignSpec> variants = List.of(
        new SignSpec("v2", 24, List.of(), null, true),
        new SignSpec("v2-sdk35", 35, List.of(), null, true),
        new SignSpec("v2-v3", 24, List.of("--v3"), null, true),
        new SignSpec("v3-only", 28, List.of("--no-v2", "--v3"), null, true),
        new SignSpec("v1-v2", 21, List.of("--v1"), null, false),
        new SignSpec("v1-only", 21, List.of("--v1", "--no-v2"), null, false),
        new SignSpec("jar-manifest", 24, List.of(), "META-INF/MANIFEST.MF", false),
        new SignSpec("jar-signature", 24, List.of(), "META-INF/OTHER.SF", false),
        new SignSpec("pin-list", 24, List.of(), "pinlist.meta", false),
        new SignSpec("pin-hints", 24, List.of(), "assets/com.android.hints.pins.txt", false),
        new SignSpec("source-stamp", 24, List.of(), "stamp-cert-sha256", false));
    for (SignSpec v : variants) {
      List<String> entries = new ArrayList<>(plain);
      if (v.extraEntry != null) entries.addAll(List.of("--entry", v.extraEntry + "=" + text));
      Path unsigned = dir.resolve(v.name + "-unsigned.apk");
      List<String> pack = new ArrayList<>(List.of("--unsigned", "--out", unsigned.toString()));
      pack.addAll(entries);
      Apk.pack(pack);
      boolean v1 = v.flags.contains("--v1");
      boolean v2 = !v.flags.contains("--no-v2");
      boolean v3 = v.flags.contains("--v3");
      Path want = dir.resolve(v.name + "-want.apk");
      Apk.sign(signer, unsigned, want, v.minSdk, v1, v2, v3);

      Path out = dir.resolve(v.name + ".apk");
      pack = new ArrayList<>(List.of("--out", out.toString(), "--min-sdk", "" + v.minSdk,
          "--keystore", ks.toString(), "--ks-pass", "android", "--key-alias", "androiddebugkey", "--key-pass", "android"));
      pack.addAll(v.flags);
      pack.addAll(entries);
      Apk.pack(pack);
      check(Files.mismatch(want, out) == -1, v.name + ": the packed APK differs from ApkSigner's at byte " + Files.mismatch(want, out));
      check(!Files.exists(dir.resolve(v.name + ".apk.unsigned")), v.name + ": the unsigned APK is left behind");
      if (v.minSdk < 26) { // From API 26 on the verifier reads the binary manifest, which this archive does not have.
        ApkVerifier.Result vr = new ApkVerifier.Builder(out.toFile())
            .setMinCheckedPlatformVersion(v.minSdk)
            .setMaxCheckedPlatformVersion(25)
            .build()
            .verify();
        check(vr.isVerified() && vr.getErrors().isEmpty(), v.name + ": ApkVerifier failed: " + vr.getErrors());
      }

      if (!v1) {
        byte[] before = Files.readAllBytes(unsigned);
        check(Apk.signInPlace(signer, unsigned, v.minSdk, v2, v3) == v.inPlace, v.name + ": expected signed in place: " + v.inPlace);
        check(v.inPlace == !Arrays.equals(before, Files.readAllBytes(unsigned)), v.name + ": the APK is changed only when it is signed in place");
      }
    }
    check(!Apk.signInPlace(signer, dir.resolve("v2-unsigned.apk"), 24, false, false), "no scheme: nothing to sign in place");

    // The most entries a zip file can have, 65535, are packed and signed; one more fails and says why.
    Path most = dir.resolve("most.ap_");
    try (Apk.ZipWriter z = new Apk.ZipWriter(most)) {
      for (int i = 0; i < 65534; i++) z.add("res/" + i, new byte[0], Apk.STORE, 1);
    }
    List<String> full = List.of("--min-sdk", "24", "--resources", most.toString(), "--entry", "a=" + text,
        "--keystore", ks.toString(), "--ks-pass", "android", "--key-alias", "androiddebugkey", "--key-pass", "android");
    List<String> pack = new ArrayList<>(List.of("--out", dir.resolve("full.apk").toString()));
    pack.addAll(full);
    Apk.pack(pack);
    try (ZipFile zip = new ZipFile(dir.resolve("full.apk").toFile())) {
      check(zip.size() == 65535, "an APK of 65535 entries has " + zip.size());
    }
    ApkVerifier.Result vr = new ApkVerifier.Builder(dir.resolve("full.apk").toFile())
        .setMinCheckedPlatformVersion(24)
        .setMaxCheckedPlatformVersion(25)
        .build()
        .verify();
    check(vr.isVerified() && vr.isVerifiedUsingV2Scheme(), "an APK of 65535 entries is signed: " + vr.getErrors());
    pack = new ArrayList<>(List.of("--out", dir.resolve("over.apk").toString(), "--entry", "b=" + text));
    pack.addAll(full);
    try {
      Apk.pack(pack);
      check(false, "an APK of 65536 entries is packed");
    } catch (java.io.IOException e) {
      check(e.getMessage().contains("65536 entries") && e.getMessage().contains("at most 65535"), "65536 entries: " + e.getMessage());
    }
    Apk.ZipWriter.checkLimits(most, 65535, 0xfffffffeL);
    try {
      Apk.ZipWriter.checkLimits(most, 1, 0xffffffffL);
      check(false, "a zip file with 4 GB of entries is written");
    } catch (java.io.IOException e) {
      check(e.getMessage().contains("less than 4 GB"), "4 GB of entries: " + e.getMessage());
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
    Path versionJson = Files.writeString(mw.resolve("version.json"), "{\"build_name\":\"2.3.4\",\"build_number\":\"42\"}");
    Path versionOut1 = mw.resolve("version_eq.txt");
    Path versionOut2 = mw.resolve("version_at.txt");
    ByteBuffer fourKbElf = ByteBuffer.allocate(64 + 56).order(ByteOrder.LITTLE_ENDIAN);
    fourKbElf.putInt(0, 0x464c457f).put(4, (byte) 2).put(5, (byte) 1).put(6, (byte) 1);
    fourKbElf.putShort(16, (short) 3).putShort(18, (short) 183);
    fourKbElf.putLong(0x20, 64).putShort(0x36, (short) 56).putShort(0x38, (short) 1);
    fourKbElf.putInt(64, 1).putLong(64 + 0x20, 0x1000).putLong(64 + 0x28, 0x1000).putLong(64 + 0x30, 0x1000);
    byte[] badElf = fourKbElf.array();
    Path badSo = Files.write(mw.resolve("libbad.so"), badElf);
    Path ignoredSo = Files.write(mw.resolve("libignored.so"), badElf);
    Path badAar = mw.resolve("ext.zip");
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(badAar))) {
      z.putNextEntry(new ZipEntry("lib/arm64-v8a/libaar.so"));
      z.write(badElf);
      z.closeEntry();
      z.putNextEntry(new ZipEntry("lib/arm64-v8a/@ignored.so"));
      z.write(badElf);
      z.closeEntry();
    }
    Path pageSizeOut = mw.resolve("pagesize.txt");
    Gson gson = new Gson();
    List<List<String>> reqArgs = List.of(
        List.of("zip", "--out", zip1.toString(), "assets/a.txt=" + f1),
        List.of("zip", "--out", zip2.toString(), "assets/b.txt=" + f2),
        List.of("no-such-subcommand"),
        List.of("pack", "--unsigned", "--out", apk1.toString(), "--stored-entry", "assets/a.txt=" + f1),
        List.of("appversion", "--version-file=" + versionJson, "--out=" + versionOut1, "--code-from-version", "--name=@pubspec.version@-dev", "--name-marker=@pubspec.version@"),
        List.of("appversion", "--version-file", versionJson.toString(), "--out", versionOut2.toString(), "--code-from-version", "--name", "@pubspec.version@", "--name-marker", "@pubspec.version@"),
        List.of(
            "pagesize",
            "--level=warn",
            "--out=" + pageSizeOut,
            "--jni-exclude=lib/arm64-v8a/@*.so",
            "--lib=lib/arm64-v8a/libbad.so",
            "--lib-file=" + badSo,
            "--lib-origin=@@external_repo+//pkg:libbad",
            "--lib=lib/arm64-v8a/@ignored.so",
            "--lib-file=" + ignoredSo,
            "--lib-origin=@@external_repo+//pkg:ignored",
            "--zip=" + badAar,
            "--zip-origin=@@external_repo+//pkg:aar"),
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
    check(responses.size() == 8 && singleplexCount == 1, "expected 7 multiplexed + 1 singleplex responses: " + responses);
    check(responses.get(1).get("exitCode").getAsInt() == 0 && names(zip1).equals(List.of("assets/a.txt")), "zip1 worker ok");
    check(responses.get(2).get("exitCode").getAsInt() == 0 && names(zip2).equals(List.of("assets/b.txt")), "zip2 worker ok");
    check(responses.get(3).get("exitCode").getAsInt() == 2
        && responses.get(3).get("output").getAsString().contains("unknown command no-such-subcommand"),
        "unknown command propagates exitCode=2 and output: " + responses.get(3));
    check(responses.get(4).get("exitCode").getAsInt() == 0 && names(apk1).equals(List.of("assets/a.txt")), "pack1 worker ok");
    check(responses.get(5).get("exitCode").getAsInt() == 0
        && Files.readString(versionOut1, StandardCharsets.UTF_8).equals("code=42\nname=2.3.4-dev\n"),
        "appversion --flag=value with @ marker in worker ok: " + responses.get(5));
    check(responses.get(6).get("exitCode").getAsInt() == 0
        && Files.readString(versionOut2, StandardCharsets.UTF_8).equals("code=42\nname=2.3.4\n"),
        "appversion standalone @ marker in worker ok (not read as @file): " + responses.get(6));
    String psReport = Files.readString(pageSizeOut, StandardCharsets.UTF_8);
    check(responses.get(7).get("exitCode").getAsInt() == 0
        && psReport.contains("@@external_repo+//pkg:libbad")
        && psReport.contains("@@external_repo+//pkg:aar")
        && !psReport.contains("@@external_repo+//pkg:ignored"),
        "pagesize --flag=value with @@ origins and @ jni-exclude in worker ok: " + psReport);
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

  private static byte[] signerCertificate(Path store, String alias) throws Exception {
    return Apk.signer(store.toString(), "android", alias, "android").getCertificates().get(0).getEncoded();
  }

  private static Integer attrId(Path jar, String name) throws Exception {
    for (com.android.ide.common.symbols.Symbol s : Resources.platformAttrs(jar.toString()).getSymbols().values()) {
      if (s.getName().equals(name)) return s.getIntValue();
    }
    return null;
  }

  /** What a worker keeps of a file is used only for a file of the same content (#1743). */
  private static void filesReplacedUnderTheWorker(Path tmp) throws Exception {
    Path dir = Files.createDirectories(tmp.resolve("replaced"));
    Path jar = stubAndroidJar(dir.resolve("android.jar"), "text", 0x0101014f);
    check(Objects.equals(attrId(jar, "text"), 0x0101014f), "the attribute of android.jar");
    stubAndroidJar(jar, "text", 0x01010150);
    check(Objects.equals(attrId(jar, "text"), 0x01010150), "an attribute whose number changed at the same path");
    stubAndroidJar(jar, "other", 0x01010151);
    check(attrId(jar, "text") == null && Objects.equals(attrId(jar, "other"), 0x01010151), "another attribute at the same path");

    // Every kind of key store that `KeyStore.getInstance(File, char[])` knows, one after the other at one path.
    Path store = dir.resolve("debug.keystore");
    List<byte[]> stores = new ArrayList<>();
    List<byte[]> certificates = new ArrayList<>();
    for (String type : List.of("PKCS12", "JKS", "JCEKS")) {
      Files.deleteIfExists(store);
      if (createDebugKeystore(store, type) == null) return;
      byte[] expected = KeyStore.getInstance(store.toFile(), "android".toCharArray()).getCertificate("androiddebugkey").getEncoded();
      check(Arrays.equals(signerCertificate(store, "androiddebugkey"), expected), "the key of a " + type + " key store at the same path");
      stores.add(Files.readAllBytes(store));
      certificates.add(expected);
    }
    Files.writeString(store, "no key store");
    try {
      signerCertificate(store, "androiddebugkey");
      check(false, "a file that is no key store signs nothing");
    } catch (java.io.IOException e) {
      check(e.getMessage().contains(store.toString()) && e.getMessage().contains("PKCS12, JKS or JCEKS"), "the failure names the file and what it is not: " + e.getMessage());
    }

    // The file changes while requests read it. An alias in other letters is a request of its own to the worker, so each
    // round has a new chance to keep a key under the name of the other file. Windows does not replace an open file.
    if (System.getProperty("os.name").toLowerCase().contains("win")) return;
    Files.write(store, stores.get(0));
    java.util.concurrent.atomic.AtomicBoolean stop = new java.util.concurrent.atomic.AtomicBoolean();
    ExecutorService pool = Executors.newSingleThreadExecutor();
    List<String> aliases = new ArrayList<>();
    try {
      Future<Integer> swaps = pool.submit(() -> {
        int n = 0;
        for (; !stop.get(); n++) {
          Path next = Files.write(dir.resolve("next"), stores.get((n + 1) % 2));
          Files.move(next, store, java.nio.file.StandardCopyOption.ATOMIC_MOVE, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        }
        return n;
      });
      for (int i = 0; i < 200; i++) {
        char[] alias = "androiddebugkey".toCharArray();
        for (int bit = 0; bit < 8; bit++) if ((i >> bit & 1) == 1) alias[bit] = Character.toUpperCase(alias[bit]);
        aliases.add(new String(alias));
        signerCertificate(store, aliases.get(i));
      }
      stop.set(true);
      check(swaps.get(30, TimeUnit.SECONDS) > 0, "the key store was replaced meanwhile");
    } finally {
      stop.set(true);
      pool.shutdownNow();
    }
    int wrong = 0;
    for (int which = 0; which < 2; which++) {
      Files.write(store, stores.get(which));
      for (String alias : aliases) if (!Arrays.equals(signerCertificate(store, alias), certificates.get(which))) wrong++;
    }
    check(wrong == 0, wrong + " of " + 2 * aliases.size() + " requests got the key of the other key store");
  }

  private static byte[] minimalClass(String internalName, String methodName, String methodDesc, String callOwner, String callName, String callDesc) {
    String superName = "java/lang/Object".equals(internalName) ? null : "java/lang/Object";
    org.objectweb.asm.ClassWriter w = new org.objectweb.asm.ClassWriter(0);
    w.visit(org.objectweb.asm.Opcodes.V11, org.objectweb.asm.Opcodes.ACC_PUBLIC, internalName, null, superName, null);
    org.objectweb.asm.MethodVisitor init = w.visitMethod(org.objectweb.asm.Opcodes.ACC_PUBLIC, "<init>", "()V", null, null);
    init.visitCode();
    if (superName != null) {
      init.visitVarInsn(org.objectweb.asm.Opcodes.ALOAD, 0);
      init.visitMethodInsn(org.objectweb.asm.Opcodes.INVOKESPECIAL, superName, "<init>", "()V", false);
    }
    init.visitInsn(org.objectweb.asm.Opcodes.RETURN);
    init.visitMaxs(superName != null ? 1 : 0, 1);
    init.visitEnd();
    if (methodName != null) {
      org.objectweb.asm.MethodVisitor m = w.visitMethod(org.objectweb.asm.Opcodes.ACC_PUBLIC | org.objectweb.asm.Opcodes.ACC_STATIC, methodName, methodDesc, null, null);
      m.visitCode();
      if (callOwner != null) {
        m.visitMethodInsn(org.objectweb.asm.Opcodes.INVOKESTATIC, callOwner, callName, callDesc, false);
        m.visitInsn(org.objectweb.asm.Opcodes.POP2);
      }
      if (methodDesc.endsWith("J")) {
        m.visitLdcInsn(42L);
        m.visitInsn(org.objectweb.asm.Opcodes.LRETURN);
        m.visitMaxs(2, 0);
      } else {
        m.visitInsn(org.objectweb.asm.Opcodes.RETURN);
        m.visitMaxs(callOwner != null ? 2 : 0, 0);
      }
      m.visitEnd();
    }
    w.visitEnd();
    return w.toByteArray();
  }

  private static void writeZipBytes(Path out, Map<String, byte[]> entries) throws Exception {
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(out))) {
      for (Map.Entry<String, byte[]> e : entries.entrySet()) {
        ZipEntry ze = new ZipEntry(e.getKey());
        ze.setTime(0);
        z.putNextEntry(ze);
        z.write(e.getValue());
        z.closeEntry();
      }
    }
  }

  /** Split L8 (`l8desugar` -> `l8trace` -> `l8` -> concat mapping) matches unsplit `shrunkL8` byte-for-byte. */
  private static void l8SplitAndParity(Path tmp) throws Exception {
    Path dir = Files.createDirectories(tmp.resolve("l8split"));

    // 1. Canonicalization unit check (unsorted blocks, unsorted members, unsorted -keeppackagenames).
    String unsortedKeep = ""
        + "-keeppackagenames j$.util,j$.time\n"
        + "-keep class j$.time.Clock {\n"
        + "  public long zone();\n"
        + "  public long now();\n"
        + "}\n"
        + "-keep class j$.time.Alpha {\n"
        + "  void zeta();\n"
        + "  void alpha();\n"
        + "}\n";
    String expectedKeep = ""
        + "-keep class j$.time.Alpha {\n"
        + "  void alpha();\n"
        + "  void zeta();\n"
        + "}\n"
        + "-keep class j$.time.Clock {\n"
        + "  public long now();\n"
        + "  public long zone();\n"
        + "}\n"
        + "-keeppackagenames j$.time,j$.util\n";
    check(Release.canonicalizeKeepRules(unsortedKeep).equals(expectedKeep),
        "canonicalizeKeepRules must sort blocks, members, and packages: " + Release.canonicalizeKeepRules(unsortedKeep));

    // 2. Minimal bootclasspath, desugar_jdk_libs jar, config, app dex, R8 mapping, and baseline profile.
    Path bootJar = dir.resolve("android.jar");
    writeZipBytes(bootJar, Map.of(
        "java/lang/Object.class", minimalClass("java/lang/Object", null, null, null, null, null)));

    Path libJar = dir.resolve("desugar_jdk_libs.jar");
    Map<String, byte[]> libClasses = new java.util.LinkedHashMap<>();
    libClasses.put("j$/time/FakeClock.class", minimalClass("j$/time/FakeClock", "now", "()J", null, null, null));
    libClasses.put("j$/time/ExtraClock.class", minimalClass("j$/time/ExtraClock", "tick", "()J", null, null, null));
    libClasses.put("j$/time/UnusedHelper.class", minimalClass("j$/time/UnusedHelper", "unused", "()V", null, null, null));
    writeZipBytes(libJar, libClasses);

    Path config = Files.writeString(dir.resolve("desugar.json"), "{\n"
        + "  \"configuration_format_version\": 100,\n"
        + "  \"group_id\": \"com.android.tools\",\n"
        + "  \"artifact_id\": \"desugar_jdk_libs\",\n"
        + "  \"version\": \"2.1.4\",\n"
        + "  \"required_compilation_api_level\": 34,\n"
        + "  \"synthesized_library_classes_package_prefix\": \"j$.\",\n"
        + "  \"identifier\": \"com.android.tools:desugar_jdk_libs:2.1.4\",\n"
        + "  \"support_all_callbacks_from_library\": false,\n"
        + "  \"common_flags\": [],\n"
        + "  \"program_flags\": [],\n"
        + "  \"library_flags\": [{\n"
        + "    \"api_level_below_or_equal\": 34,\n"
        + "    \"maintain_prefix\": [\"j$.time.\"]\n"
        + "  }],\n"
        + "  \"shrinker_config\": [\"-dontwarn java.lang.Object\"]\n"
        + "}\n");

    Path appJar1 = dir.resolve("app1.jar");
    Path appJar2 = dir.resolve("app2.jar");
    writeZipBytes(appJar1, Map.of("p/CallerOne.class", minimalClass("p/CallerOne", "go", "()V", "j$/time/FakeClock", "now", "()J")));
    writeZipBytes(appJar2, Map.of("p/CallerTwo.class", minimalClass("p/CallerTwo", "go", "()V", "j$/time/ExtraClock", "tick", "()J")));

    Path appDexZip1 = dir.resolve("app1-dex.zip");
    Path appDexZip2 = dir.resolve("app2-dex.zip");
    Dexing.dex(List.of("--release", "--min-api", "24", "--lib", bootJar.toString(),
        "--output", appDexZip1.toString(), "--globals", dir.resolve("g1").toString(), appJar1.toString()), System.err);
    Dexing.dex(List.of("--release", "--min-api", "24", "--lib", bootJar.toString(),
        "--output", appDexZip2.toString(), "--globals", dir.resolve("g2").toString(), appJar2.toString()), System.err);

    // Build two multi-dex zips with opposite entry order to test order independence.
    byte[] dex1;
    byte[] dex2;
    try (ZipFile z1 = new ZipFile(appDexZip1.toFile()); ZipFile z2 = new ZipFile(appDexZip2.toFile())) {
      dex1 = z1.getInputStream(z1.getEntry("classes.dex")).readAllBytes();
      dex2 = z2.getInputStream(z2.getEntry("classes.dex")).readAllBytes();
    }
    Path combinedDexA = dir.resolve("combined-a.zip");
    Path combinedDexB = dir.resolve("combined-b.zip");
    Map<String, byte[]> mapA = new java.util.LinkedHashMap<>();
    mapA.put("classes.dex", dex1);
    mapA.put("classes2.dex", dex2);
    Map<String, byte[]> mapB = new java.util.LinkedHashMap<>();
    mapB.put("classes2.dex", dex2);
    mapB.put("classes.dex", dex1);
    writeZipBytes(combinedDexA, mapA);
    writeZipBytes(combinedDexB, mapB);

    Path r8Mapping = Files.writeString(dir.resolve("r8-mapping.txt"),
        "# compiler: R8\n# pg_map_id: deadbeef1234\np.CallerOne -> a.a:\n    1:1:void <init>() -> <init>\n");
    Path profileIn = Files.writeString(dir.resolve("merged-profile.txt"),
        "HSPLj$/time/FakeClock;->now()J\nLj$/time/*;\n");

    // 3. Unsplit `shrunkL8` reference run.
    Path unsplitZip = dir.resolve("unsplit.zip");
    Path unsplitMapping = dir.resolve("unsplit-mapping.txt");
    Path unsplitProfile = dir.resolve("unsplit-profile.txt");
    ByteArrayOutputStream unsplitErr = new ByteArrayOutputStream();
    Dexing.l8(List.of(
        "--release",
        "--min-api", "24",
        "--lib", bootJar.toString(),
        "--desugared-lib-config", config.toString(),
        "--app-dex", combinedDexA.toString(),
        "--mapping", r8Mapping.toString(),
        "--out-mapping", unsplitMapping.toString(),
        "--profile", profileIn.toString(),
        "--out-profile", unsplitProfile.toString(),
        "--output", unsplitZip.toString(),
        libJar.toString()), new PrintStream(unsplitErr, true, StandardCharsets.UTF_8));
    check(unsplitErr.size() == 0, "unsplit l8 unexpected stderr: " + unsplitErr);

    // 4. Split run: l8desugar -> l8trace (repeated & order-swapped) -> l8 -> concat mapping.
    Path desugaredJar = dir.resolve("desugared.jar");
    ByteArrayOutputStream desugarErr = new ByteArrayOutputStream();
    Dexing.l8Desugar(List.of(
        "--release",
        "--min-api", "24",
        "--lib", bootJar.toString(),
        "--desugared-lib-config", config.toString(),
        "--output", desugaredJar.toString(),
        libJar.toString()), new PrintStream(desugarErr, true, StandardCharsets.UTF_8));
    check(Files.exists(desugaredJar) && Files.size(desugaredJar) > 0, "l8desugar produced empty jar");
    check(desugarErr.size() == 0, "l8desugar unexpected stderr: " + desugarErr);

    Path keepA = dir.resolve("keepA.txt");
    Path mapIdA = dir.resolve("mapIdA.txt");
    Path keepB = dir.resolve("keepB.txt");
    Path mapIdB = dir.resolve("mapIdB.txt");
    ByteArrayOutputStream traceErr = new ByteArrayOutputStream();
    Dexing.l8Trace(List.of(
        "--desugared-jar", desugaredJar.toString(),
        "--lib", bootJar.toString(),
        "--app-dex", combinedDexA.toString(),
        "--mapping", r8Mapping.toString(),
        "--out-keep-rules", keepA.toString(),
        "--out-map-id", mapIdA.toString()), new PrintStream(traceErr, true, StandardCharsets.UTF_8));
    Dexing.l8Trace(List.of(
        "--desugared-jar", desugaredJar.toString(),
        "--lib", bootJar.toString(),
        "--app-dex", combinedDexB.toString(),
        "--mapping", r8Mapping.toString(),
        "--out-keep-rules", keepB.toString(),
        "--out-map-id", mapIdB.toString()), new PrintStream(traceErr, true, StandardCharsets.UTF_8));
    check(traceErr.size() == 0, "l8trace unexpected stderr: " + traceErr);
    check(Files.readString(mapIdA).equals("deadbeef1234\n"), "map_id.txt must hold only the map id: " + Files.readString(mapIdA));
    check(Arrays.equals(Files.readAllBytes(keepA), Files.readAllBytes(keepB)),
        "l8trace keep_rules.txt must be deterministic across repeated/reordered runs");
    check(Arrays.equals(Files.readAllBytes(mapIdA), Files.readAllBytes(mapIdB)),
        "l8trace map_id.txt must be deterministic");
    String keepText = Files.readString(keepA);
    check(keepText.contains("j$.time.FakeClock") && keepText.contains("j$.time.ExtraClock"),
        "keep_rules.txt must keep referenced classes (desugared=" + names(desugaredJar) + "): [" + keepText + "]");
    check(!keepText.contains("UnusedHelper"), "keep_rules.txt must not keep unreferenced classes: " + keepText);

    // Empty / missing mapping writes empty map_id.txt.
    Path noMapId = dir.resolve("noMapId.txt");
    Dexing.l8Trace(List.of(
        "--desugared-jar", desugaredJar.toString(),
        "--lib", bootJar.toString(),
        "--app-dex", combinedDexA.toString(),
        "--out-keep-rules", dir.resolve("keepNoMap.txt").toString(),
        "--out-map-id", noMapId.toString()), new PrintStream(traceErr, true, StandardCharsets.UTF_8));
    check(Files.readString(noMapId).isEmpty(), "l8trace without --mapping must write empty map_id.txt");

    Path splitZip = dir.resolve("split.zip");
    Path l8OwnMapping = dir.resolve("l8-own-mapping.txt");
    Path splitProfile = dir.resolve("split-profile.txt");
    ByteArrayOutputStream l8Err = new ByteArrayOutputStream();
    Dexing.l8(List.of(
        "--release",
        "--min-api", "24",
        "--lib", bootJar.toString(),
        "--desugared-lib-config", config.toString(),
        "--desugared-jar", desugaredJar.toString(),
        "--keep-rules", keepA.toString(),
        "--map-id", mapIdA.toString(),
        "--out-mapping", l8OwnMapping.toString(),
        "--profile", profileIn.toString(),
        "--out-profile", splitProfile.toString(),
        "--output", splitZip.toString(),
        libJar.toString()), new PrintStream(l8Err, true, StandardCharsets.UTF_8));
    check(l8Err.size() == 0, "split l8 unexpected stderr: " + l8Err);

    String ownMapText = Files.readString(l8OwnMapping);
    check(ownMapText.startsWith("\n# L8 Desugaring Mapping\n"),
        "l8 own mapping must start with L8 header: " + ownMapText);
    check(!ownMapText.contains("CallerOne"), "l8 own mapping must not duplicate R8 mapping");

    ByteArrayOutputStream joined = new ByteArrayOutputStream();
    joined.write(Files.readAllBytes(r8Mapping));
    joined.write(Files.readAllBytes(l8OwnMapping));
    byte[] splitMappingBytes = joined.toByteArray();

    check(Arrays.equals(Files.readAllBytes(unsplitZip), Files.readAllBytes(splitZip)),
        "split L8 dex zip must match unsplit shrunkL8 byte-for-byte");
    check(Arrays.equals(Files.readAllBytes(unsplitMapping), splitMappingBytes),
        "concatenated R8 + L8 mapping must match unsplit shrunkL8 byte-for-byte");
    check(Arrays.equals(Files.readAllBytes(unsplitProfile), Files.readAllBytes(splitProfile)),
        "split L8 rewritten profile must match unsplit shrunkL8 byte-for-byte");

    // 5. Worker-mode round-trip for l8desugar, l8trace, l8 + err isolation on failure.
    Path workerDesugared = dir.resolve("w-desugared.jar");
    Path workerKeep = dir.resolve("w-keep.txt");
    Path workerMapId = dir.resolve("w-mapid.txt");
    Path workerMapping = dir.resolve("w-mapping.txt");
    Path workerProfile = dir.resolve("w-profile.txt");
    Path workerZip = dir.resolve("w-split.zip");
    Gson gson = new Gson();
    List<List<String>> workerReqs = List.of(
        List.of("l8desugar", "--release", "--min-api", "24", "--lib", bootJar.toString(),
            "--desugared-lib-config", config.toString(), "--output", workerDesugared.toString(), libJar.toString()),
        List.of("l8trace", "--desugared-jar", desugaredJar.toString(), "--lib", bootJar.toString(),
            "--app-dex", combinedDexA.toString(), "--mapping", r8Mapping.toString(),
            "--out-keep-rules", workerKeep.toString(), "--out-map-id", workerMapId.toString()),
        List.of("l8", "--release", "--min-api", "24", "--lib", bootJar.toString(),
            "--desugared-lib-config", config.toString(), "--desugared-jar", desugaredJar.toString(),
            "--keep-rules", keepA.toString(), "--map-id", mapIdA.toString(),
            "--out-mapping", workerMapping.toString(),
            "--profile", profileIn.toString(), "--out-profile", workerProfile.toString(),
            "--output", workerZip.toString(), libJar.toString()),
        List.of("l8trace", "--desugared-jar", dir.resolve("missing.jar").toString(), "--lib", bootJar.toString(),
            "--app-dex", combinedDexA.toString(), "--out-keep-rules", dir.resolve("bad-keep.txt").toString(),
            "--out-map-id", dir.resolve("bad-id.txt").toString()));
    StringBuilder workerLines = new StringBuilder();
    for (int i = 0; i < workerReqs.size(); i++) {
      JsonObject req = new JsonObject();
      JsonArray arr = new JsonArray();
      for (String arg : workerReqs.get(i)) arr.add(arg);
      req.add("arguments", arr);
      req.addProperty("requestId", i + 1);
      workerLines.append(gson.toJson(req)).append('\n');
    }
    ByteArrayOutputStream wOut = new ByteArrayOutputStream();
    ByteArrayOutputStream wErr = new ByteArrayOutputStream();
    AndroidTool.serveWorker(
        new BufferedReader(new StringReader(workerLines.toString())),
        new PrintStream(wOut, true, StandardCharsets.UTF_8),
        new PrintStream(wErr, true, StandardCharsets.UTF_8));
    Map<Integer, JsonObject> wResp = new ConcurrentHashMap<>();
    for (String line : wOut.toString(StandardCharsets.UTF_8).split("\n")) {
      if (line.isBlank()) continue;
      JsonObject r = JsonParser.parseString(line).getAsJsonObject();
      wResp.put(r.get("requestId").getAsInt(), r);
    }
    check(wResp.size() == 4, "expected 4 worker responses for L8 subcommands: " + wResp);
    check(wResp.get(1).get("exitCode").getAsInt() == 0 && Files.exists(workerDesugared), "worker l8desugar ok");
    check(wResp.get(2).get("exitCode").getAsInt() == 0 && Arrays.equals(Files.readAllBytes(keepA), Files.readAllBytes(workerKeep)), "worker l8trace ok");
    check(wResp.get(3).get("exitCode").getAsInt() == 0
        && Arrays.equals(Files.readAllBytes(splitZip), Files.readAllBytes(workerZip))
        && Arrays.equals(Files.readAllBytes(l8OwnMapping), Files.readAllBytes(workerMapping))
        && Arrays.equals(Files.readAllBytes(splitProfile), Files.readAllBytes(workerProfile)),
        "worker l8 ok: " + wResp.get(3));
    check(wResp.get(4).get("exitCode").getAsInt() == 1 && wResp.get(4).get("output").getAsString().contains("l8trace failed"),
        "worker l8trace failure must isolate error to request output: " + wResp.get(4));
  }

  /** Runs `bundle` repeatedly/concurrently through `AndroidTool.serveWorker`, checking parity and temp cleanup. */
  private static void bundleWorkerAndTempCleanup(Path tmp) throws Exception {
    Path bw = Files.createDirectories(tmp.resolve("bw"));
    Path dexJar = bw.resolve("hello.jar");
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(dexJar))) {
      z.putNextEntry(new ZipEntry("p/Hello.class"));
      z.write(helloClass());
      z.closeEntry();
    }
    Path dexZip = bw.resolve("dex.zip");
    Dexing.dex(List.of("--min-api", "24", "--output", dexZip.toString(), "--globals", bw.resolve("globals").toString(), dexJar.toString()),
        new PrintStream(new ByteArrayOutputStream()));

    Path resZip = bw.resolve("res.zip");
    byte[] manifestProto = com.android.aapt.Resources.XmlNode.newBuilder()
        .setElement(com.android.aapt.Resources.XmlElement.newBuilder()
            .setName("manifest")
            .addNamespaceDeclaration(com.android.aapt.Resources.XmlNamespace.newBuilder()
                .setPrefix("android")
                .setUri("http://schemas.android.com/apk/res/android"))
            .addAttribute(com.android.aapt.Resources.XmlAttribute.newBuilder()
                .setName("package")
                .setValue("dev.rdf.test"))
            .addAttribute(com.android.aapt.Resources.XmlAttribute.newBuilder()
                .setNamespaceUri("http://schemas.android.com/apk/res/android")
                .setName("versionCode")
                .setResourceId(0x0101021b)
                .setValue("1")
                .setCompiledItem(com.android.aapt.Resources.Item.newBuilder()
                    .setPrim(com.android.aapt.Resources.Primitive.newBuilder().setIntDecimalValue(1))))
            .addAttribute(com.android.aapt.Resources.XmlAttribute.newBuilder()
                .setNamespaceUri("http://schemas.android.com/apk/res/android")
                .setName("versionName")
                .setResourceId(0x0101021c)
                .setValue("1.0.0"))
            .addChild(com.android.aapt.Resources.XmlNode.newBuilder()
                .setElement(com.android.aapt.Resources.XmlElement.newBuilder().setName("application"))))
        .build()
        .toByteArray();
    byte[] emptyTable = com.android.aapt.Resources.ResourceTable.getDefaultInstance().toByteArray();
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(resZip))) {
      z.putNextEntry(new ZipEntry("AndroidManifest.xml"));
      z.write(manifestProto);
      z.closeEntry();
      z.putNextEntry(new ZipEntry("resources.pb"));
      z.write(emptyTable);
      z.closeEntry();
    }

    Path ks = createDebugKeystore(bw.resolve("bundle.keystore"));
    Path out1 = bw.resolve("out/one.aab");
    Path out2 = bw.resolve("out/two.aab");
    Path outUnsigned = bw.resolve("out/unsigned.aab");
    Path outBad = bw.resolve("out/bad.aab");
    List<List<String>> reqs = new ArrayList<>();
    if (ks != null) {
      reqs.add(List.of("bundle", "--out", out1.toString(), "--resources", resZip.toString(),
          "--dex", dexZip.toString(), "--min-sdk", "24",
          "--keystore", ks.toString(), "--ks-pass", "android", "--key-alias", "androiddebugkey", "--key-pass", "android"));
      reqs.add(List.of("bundle", "--out", out2.toString(), "--resources", resZip.toString(),
          "--dex", dexZip.toString(), "--min-sdk", "24",
          "--keystore", ks.toString(), "--ks-pass", "android", "--key-alias", "androiddebugkey", "--key-pass", "android"));
    }
    reqs.add(List.of("bundle", "--out", outUnsigned.toString(), "--resources", resZip.toString(),
        "--dex", dexZip.toString(), "--min-sdk", "24", "--unsigned"));
    reqs.add(List.of("bundle", "--out", outBad.toString(), "--resources", bw.resolve("missing.zip").toString(),
        "--min-sdk", "24", "--unsigned"));

    Gson gson = new Gson();
    StringBuilder lines = new StringBuilder();
    for (int i = 0; i < reqs.size(); i++) {
      JsonObject req = new JsonObject();
      JsonArray arr = new JsonArray();
      for (String arg : reqs.get(i)) arr.add(arg);
      req.add("arguments", arr);
      req.addProperty("requestId", i + 1);
      lines.append(gson.toJson(req)).append('\n');
    }
    ByteArrayOutputStream wOut = new ByteArrayOutputStream();
    ByteArrayOutputStream wErr = new ByteArrayOutputStream();
    AndroidTool.serveWorker(
        new BufferedReader(new StringReader(lines.toString())),
        new PrintStream(wOut, true, StandardCharsets.UTF_8),
        new PrintStream(wErr, true, StandardCharsets.UTF_8));

    Map<Integer, JsonObject> resps = new ConcurrentHashMap<>();
    for (String line : wOut.toString(StandardCharsets.UTF_8).split("\n")) {
      if (line.isBlank()) continue;
      JsonObject r = JsonParser.parseString(line).getAsJsonObject();
      resps.put(r.get("requestId").getAsInt(), r);
    }
    check(resps.size() == reqs.size(), "expected " + reqs.size() + " bundle worker responses, got " + resps.size());
    int idx = 1;
    if (ks != null) {
      int id1 = idx++;
      int id2 = idx++;
      check(resps.get(id1).get("exitCode").getAsInt() == 0 && Files.exists(out1), "worker bundle1 ok: " + resps.get(id1));
      check(resps.get(id2).get("exitCode").getAsInt() == 0 && Files.exists(out2), "worker bundle2 ok: " + resps.get(id2));
      if (Files.exists(out1) && Files.exists(out2)) {
        check(Arrays.equals(Files.readAllBytes(out1), Files.readAllBytes(out2)),
            "repeated RdfBundle worker runs must produce identical AAB bytes");
      }
      if (Files.exists(out1)) {
        ApkVerifier.Result vr = new ApkVerifier.Builder(out1.toFile())
            .setMinCheckedPlatformVersion(24)
            .setMaxCheckedPlatformVersion(24)
            .build()
            .verify();
        check(vr.isVerified() && vr.isVerifiedUsingV1Scheme() && vr.getErrors().isEmpty(),
            "worker-built bundle must verify v1 signature: " + vr.getErrors());
        List<String> entries = names(out1);
        check(entries.contains("BundleConfig.pb")
                && entries.contains("base/manifest/AndroidManifest.xml")
                && entries.contains("base/dex/classes.dex"),
            "worker-built bundle entries missing: " + entries);
      }
    }
    int unsignedId = idx++;
    int badId = idx;
    check(resps.get(unsignedId).get("exitCode").getAsInt() == 0 && Files.exists(outUnsigned),
        "unsigned worker bundle ok: " + resps.get(unsignedId));
    check(resps.get(badId).get("exitCode").getAsInt() == 1
            && resps.get(badId).get("output").getAsString().contains("bundle failed"),
        "failing worker bundle must isolate error to request output: " + resps.get(badId));
    try (var s = Files.list(bw.resolve("out"))) {
      List<String> leftovers = s.map(p -> p.getFileName().toString()).filter(n -> n.startsWith("bundle")).toList();
      check(leftovers.isEmpty(), "bundle worker must leave no temp dirs behind, found: " + leftovers);
    }
  }

  private static void artProfile(Path tmp) throws Exception {
    Path dir = Files.createDirectories(tmp.resolve("artprofile"));
    Path dexZip = tmp.resolve("hello-dex.zip");
    Path rawDex = tmp.resolve("globals-dex/out/g1.dex");
    Path profTxt = dir.resolve("baseline-prof.txt");
    Files.writeString(profTxt, "HSPLp/Hello;-><init>()V\n");
    Path outProf = dir.resolve("baseline.prof");
    Path outProfm = dir.resolve("baseline.profm");
    ByteArrayOutputStream err = new ByteArrayOutputStream();
    int rc = Release.artProfile(
        List.of(
            "--profile", profTxt.toString(),
            "--dex", dexZip.toString(),
            "--dex", rawDex.toString(),
            "--out-prof", outProf.toString(),
            "--out-profm", outProfm.toString()),
        new PrintStream(err, true, StandardCharsets.UTF_8));
    check(rc == 0, "artProfile failed (" + rc + "): " + err.toString(StandardCharsets.UTF_8));
    byte[] profBytes = Files.exists(outProf) ? Files.readAllBytes(outProf) : new byte[0];
    byte[] profmBytes = Files.exists(outProfm) ? Files.readAllBytes(outProfm) : new byte[0];
    check(profBytes.length > 4 && profBytes[0] == 'p' && profBytes[1] == 'r' && profBytes[2] == 'o' && profBytes[3] == 0,
        "baseline.prof missing magic header: len=" + profBytes.length);
    check(profmBytes.length > 4 && profmBytes[0] == 'p' && profmBytes[1] == 'r' && profmBytes[2] == 'm' && profmBytes[3] == 0,
        "baseline.profm missing magic header: len=" + profmBytes.length);
  }

  /**
   * No tool left a file under `dir` open. Windows does not delete or replace an open file, so there the tool
   * itself or a later build fails; Linux lists the open files, so the fault shows on every pull request.
   */
  private static void closed(String after, Path dir) throws Exception {
    Path fds = Path.of("/proc/self/fd");
    if (!Files.isDirectory(fds)) return;
    List<Path> links;
    try (Stream<Path> s = Files.list(fds)) {
      links = s.toList();
    }
    for (Path link : links) {
      String file;
      try {
        file = Files.readSymbolicLink(link).toString();
      } catch (java.nio.file.NoSuchFileException e) {
        continue; // The listing's own.
      }
      check(!file.startsWith(dir.toString()), "open after " + after + ": " + file);
    }
  }

  public static void main(String[] args) throws Exception {
    String verbose = null;
    String androidJar = null;
    for (int i = 0; i + 1 < args.length; i += 2) {
      if (args[i].equals("--verbose-synthetic-names")) verbose = args[i + 1];
      else if (args[i].equals("--android-jar")) androidJar = args[i + 1];
    }
    Path tmp = Files.createTempDirectory("tools-test");
    optionalSetters(verbose);
    resourceParser(tmp);
    closed("resourceParser", tmp);
    packagingPatterns();
    javaResources(tmp);
    closed("javaResources", tmp);
    resourceDirectories(tmp);
    closed("resourceDirectories", tmp);
    dexing(tmp, androidJar);
    closed("dexing", tmp);
    artProfile(tmp);
    closed("artProfile", tmp);
    strip(tmp);
    closed("strip", tmp);
    packagingSettings(tmp);
    closed("packagingSettings", tmp);
    nativeDirAndJniPickFirsts(tmp);
    closed("nativeDirAndJniPickFirsts", tmp);
    nativeDirKeepDebugSymbolsAndPickFirsts(tmp);
    closed("nativeDirKeepDebugSymbolsAndPickFirsts", tmp);
    nativeAssets(tmp);
    closed("nativeAssets", tmp);
    storedPayload(tmp);
    closed("storedPayload", tmp);
    bundleDeflate(tmp);
    apkSignInPlace(tmp);
    bundleStreamSign(tmp);
    closed("bundleStreamSign", tmp);
    multiplexWorkerAndCaches(tmp);
    closed("multiplexWorkerAndCaches", tmp);
    filesReplacedUnderTheWorker(tmp);
    closed("filesReplacedUnderTheWorker", tmp);
    l8SplitAndParity(tmp);
    closed("l8SplitAndParity", tmp);
    bundleWorkerAndTempCleanup(tmp);
    closed("bundleWorkerAndTempCleanup", tmp);
    if (!failures.isEmpty()) {
      for (String f : failures) System.err.println("FAIL: " + f);
      System.exit(1);
    }
    System.out.println("ok");
  }
}
