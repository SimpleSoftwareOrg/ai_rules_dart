// The 16 KB page check of native libraries (PageSize.java) against small made-up ELF files: LOAD
// alignment, the RELRO rule, 32-bit and non-ELF files, and the `pagesize` command's report and levels.
package rules_flutter.android;

import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

public final class PageSizeTest {
  private static final List<String> failures = new ArrayList<>();

  private static void check(boolean ok, String message) {
    if (!ok) failures.add(message);
  }

  /** A program header: type, vaddr, memsz, align. */
  private static long[] ph(long type, long vaddr, long memsz, long align) {
    return new long[] {type, vaddr, memsz, align};
  }

  private static final long LOAD = 1;
  private static final long RELRO = 0x6474e552L;
  private static final long DYNAMIC = 2;

  /** A 64-bit little-endian ELF file of aarch64 (183) with these program headers. */
  static byte[] elf64(long[]... phs) {
    ByteBuffer b = ByteBuffer.allocate(64 + 56 * phs.length).order(ByteOrder.LITTLE_ENDIAN);
    b.putInt(0, 0x464c457f).put(4, (byte) 2).put(5, (byte) 1).put(6, (byte) 1);
    b.putShort(16, (short) 3).putShort(18, (short) 183);
    b.putLong(0x20, 64).putShort(0x36, (short) 56).putShort(0x38, (short) phs.length);
    for (int i = 0; i < phs.length; i++) {
      int p = 64 + 56 * i;
      b.putInt(p, (int) phs[i][0]);
      b.putLong(p + 0x08, phs[i][1]); // offset: as vaddr, it does not matter here
      b.putLong(p + 0x10, phs[i][1]);
      b.putLong(p + 0x18, phs[i][1]);
      b.putLong(p + 0x20, phs[i][2]);
      b.putLong(p + 0x28, phs[i][2]);
      b.putLong(p + 0x30, phs[i][3]);
    }
    return b.array();
  }

  /** A 32-bit ELF file of armeabi-v7a (40), with a LOAD segment aligned to 4 KB. */
  static byte[] elf32() {
    ByteBuffer b = ByteBuffer.allocate(52 + 32).order(ByteOrder.LITTLE_ENDIAN);
    b.putInt(0, 0x464c457f).put(4, (byte) 1).put(5, (byte) 1).put(6, (byte) 1);
    b.putShort(16, (short) 3).putShort(18, (short) 40);
    b.putInt(0x1c, 52).putShort(0x2a, (short) 32).putShort(0x2c, (short) 1);
    b.putInt(52, 1).putInt(52 + 0x1c, 0x1000);
    return b.array();
  }

  private static List<String> problems(byte[] elf) {
    return PageSize.problems(ByteBuffer.wrap(elf));
  }

  // Google's examples (developer.android.com/guide/practices/page-sizes), and the 4 KB case.
  static final byte[] ALIGNED = elf64(ph(LOAD, 0, 0xcfaf0, 0x4000), ph(LOAD, 0xdfaf0, 0x3510, 0x4000), ph(RELRO, 0xdfaf0, 0x510, 1));
  static final byte[] FOUR_KB = elf64(ph(LOAD, 0, 0xcfaf0, 0x1000), ph(LOAD, 0xd0af0, 0x3510, 0x1000), ph(DYNAMIC, 0xd0af0, 0x100, 8));
  static final byte[] RELRO_SHARED = elf64(ph(LOAD, 0, 0xcfaf0, 0x4000), ph(LOAD, 0xdfaf0, 0x4510, 0x4000), ph(RELRO, 0xdfaf0, 0x1510, 1));
  static final byte[] RELRO_OWN_LOAD = elf64(ph(LOAD, 0, 0x680, 0x4000), ph(LOAD, 0x4680, 0x980, 0x4000), ph(RELRO, 0x4680, 0x980, 1));
  static final byte[] NO_RELRO = elf64(ph(LOAD, 0, 0x680, 0x4000), ph(LOAD, 0x4680, 0x1d8, 0x4000));

  private static void reader() {
    check(problems(ALIGNED).isEmpty(), "aligned, RELRO ends at 16 KB: " + problems(ALIGNED));
    check(problems(NO_RELRO).isEmpty(), "no RELRO segment: " + problems(NO_RELRO));
    check(problems(RELRO_OWN_LOAD).isEmpty(), "RELRO fills the rest of its LOAD segment: " + problems(RELRO_OWN_LOAD));
    List<String> four = problems(FOUR_KB);
    check(four.size() == 1 && four.get(0).contains("aligned to 4 KB"), "4 KB LOAD alignment: " + four);
    List<String> relro = problems(RELRO_SHARED);
    check(relro.size() == 1 && relro.get(0).contains("RELRO") && relro.get(0).contains("0xe1000"), "RELRO shares a page with data: " + relro);
    byte[] both = elf64(ph(LOAD, 0, 0xcfaf0, 0x1000), ph(LOAD, 0xdfaf0, 0x4510, 0x1000), ph(RELRO, 0xdfaf0, 0x1510, 1));
    check(problems(both).size() == 2, "4 KB and RELRO are two reasons: " + problems(both));
    check(problems(elf32()).isEmpty(), "a 32-bit library is not checked: " + problems(elf32()));
    check(problems("not an ELF file at all, but long enough to be read as one: 0123456789012345678901234567890".getBytes(StandardCharsets.UTF_8)).isEmpty(),
        "a file that is not ELF is left to the ELF machine check");
    check(problems(new byte[10]).isEmpty(), "a short file is left to the ELF machine check");
    byte[] broken = elf64(ph(LOAD, 0, 0x680, 0x1000));
    ByteBuffer.wrap(broken).order(ByteOrder.LITTLE_ENDIAN).putLong(0x20, 1 << 20);
    check(problems(broken).size() == 1 && problems(broken).get(0).contains("outside"), "program headers outside the file: " + problems(broken));
    // A crafted offset that overflows `phoff + size` to a small or negative number: a finding, no crash.
    for (long phoff : new long[] {Long.MAX_VALUE - 10, Long.MAX_VALUE, Long.MIN_VALUE, -56, 0x7fffffffL + 1}) {
      byte[] crafted = elf64(ph(LOAD, 0, 0x680, 0x1000));
      ByteBuffer.wrap(crafted).order(ByteOrder.LITTLE_ENDIAN).putLong(0x20, phoff);
      List<String> found;
      try {
        found = problems(crafted);
      } catch (RuntimeException e) {
        check(false, "program header offset " + phoff + " crashes the reader: " + e);
        continue;
      }
      check(found.size() == 1 && found.get(0).contains("not a well-formed ELF file"), "program header offset " + phoff + ": " + found);
    }
    // A table that ends exactly at the end of the file is read; one byte short is malformed.
    byte[] exact = elf64(ph(LOAD, 0, 0x680, 0x4000));
    check(problems(exact).isEmpty(), "a table that ends at the end of the file: " + problems(exact));
    byte[] short1 = java.util.Arrays.copyOf(exact, exact.length - 1);
    check(problems(short1).size() == 1 && problems(short1).get(0).contains("not a well-formed"), "a table one byte past the end: " + problems(short1));
    check(PageSize.abi("lib/arm64-v8a/libfoo.so").equals("arm64-v8a") && PageSize.abi("assets/x.so") == null, "the ABI of an entry");
  }

  private static int run(PrintStream err, String... args) throws Exception {
    return PageSize.run(List.of(args), err);
  }

  private static void command(Path tmp) throws Exception {
    Path dir = Files.createDirectories(tmp.resolve("x86_64"));
    Files.write(tmp.resolve("libgood.so"), ALIGNED);
    Files.write(tmp.resolve("libold.so"), FOUR_KB);
    Files.write(tmp.resolve("libold32.so"), elf32());
    Files.write(dir.resolve("libhook.so"), RELRO_SHARED);
    Path zip = tmp.resolve("part.zip");
    try (ZipOutputStream z = new ZipOutputStream(Files.newOutputStream(zip))) {
      for (String[] e : new String[][] {{"lib/arm64-v8a/libaar.so", "old"}, {"lib/armeabi-v7a/libaar.so", "old32"}, {"assets/x.so", "old"}}) {
        z.putNextEntry(new ZipEntry(e[0]));
        z.write(e[1].equals("old") ? FOUR_KB : elf32());
        z.closeEntry();
      }
    }
    List<String> base = new ArrayList<>(List.of(
        "--lib", "lib/arm64-v8a/libgood.so", "--lib-file", tmp.resolve("libgood.so").toString(), "--lib-origin", "io.flutter:arm64_v8a_release:1.0.0",
        "--lib", "lib/arm64-v8a/libold.so", "--lib-file", tmp.resolve("libold.so").toString(), "--lib-origin", "com.example:old:1.0",
        // The same library from a second source with the same origin (a split of a debug build): reported once.
        "--lib", "lib/arm64-v8a/libold.so", "--lib-file", tmp.resolve("libold.so").toString(), "--lib-origin", "com.example:old:1.0",
        "--lib", "lib/armeabi-v7a/libold.so", "--lib-file", tmp.resolve("libold32.so").toString(), "--lib-origin", "com.example:old:1.0",
        "--lib", "lib/x86_64/", "--lib-file", dir.toString(), "--lib-origin", "//:app (build hooks)",
        "--zip", zip.toString(), "--zip-origin", "//:module_aar"));
    Path out = tmp.resolve("report.txt");

    ByteArrayOutputStream buf = new ByteArrayOutputStream();
    List<String> warn = new ArrayList<>(base);
    warn.addAll(List.of("--level", "warn", "--out", out.toString()));
    int code = PageSize.run(warn, new PrintStream(buf, true, StandardCharsets.UTF_8));
    String said = buf.toString(StandardCharsets.UTF_8);
    check(code == 0, "warn does not fail the build: " + code);
    check(said.startsWith("warning: 3 native libraries are"), "one message for all wrong libraries:\n" + said);
    check(said.contains("lib/arm64-v8a/libold.so (from com.example:old:1.0): a LOAD segment is aligned to 4 KB"), "names the library and its Maven coordinate:\n" + said);
    check(said.indexOf("libold.so") == said.lastIndexOf("libold.so"), "a library is reported once:\n" + said);
    check(said.contains("lib/x86_64/libhook.so (from //:app (build hooks)): its RELRO segment"), "names a library of a directory and the RELRO reason:\n" + said);
    check(said.contains("lib/arm64-v8a/libaar.so (from //:module_aar)"), "names a library of a zip part:\n" + said);
    check(!said.contains("libgood") && !said.contains("armeabi-v7a") && !said.contains("assets/"), "nothing about good, 32-bit or non-library files:\n" + said);
    check(said.contains("1 February 2027") && said.contains("max-page-size=16384") && said.contains("page_size_check"), "says the date and the fixes:\n" + said);
    check(Files.readString(out).equals(said), "the report is the output");

    buf.reset();
    List<String> error = new ArrayList<>(base);
    error.addAll(List.of("--level", "error", "--out", out.toString()));
    check(PageSize.run(error, new PrintStream(buf, true, StandardCharsets.UTF_8)) == 1, "error fails the build");
    check(buf.toString(StandardCharsets.UTF_8).startsWith("error: 3 native libraries"), "error says so: " + buf);

    buf.reset();
    List<String> filtered = new ArrayList<>(base);
    filtered.addAll(List.of("--level", "error", "--out", out.toString(), "--jni-exclude", "**/libold.so", "--jni-exclude", "lib/x86_64/*"));
    check(PageSize.run(filtered, new PrintStream(buf, true, StandardCharsets.UTF_8)) == 1, "the zip part's library is still wrong");
    String f = buf.toString(StandardCharsets.UTF_8);
    check(f.startsWith("error: 1 native library is") && f.contains("libaar.so") && !f.contains("libold.so") && !f.contains("x86_64"),
        "not what the app's jniLibs excludes:\n" + f);

    buf.reset();
    check(run(new PrintStream(buf, true, StandardCharsets.UTF_8), "--level", "error", "--out", out.toString(),
        "--lib", "lib/arm64-v8a/libgood.so", "--lib-file", tmp.resolve("libgood.so").toString(), "--lib-origin", "x") == 0, "a good app passes with error");
    check(buf.size() == 0 && Files.readString(out).isEmpty(), "and prints nothing: " + buf);
  }

  public static void main(String[] args) throws Exception {
    reader();
    Path tmp = Files.createTempDirectory("pagesize");
    command(tmp);
    if (!failures.isEmpty()) {
      for (String f : failures) System.err.println("FAIL: " + f);
      System.exit(1);
    }
    System.out.println("ok");
  }
}
