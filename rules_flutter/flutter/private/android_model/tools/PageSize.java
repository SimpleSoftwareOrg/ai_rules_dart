// Native libraries on devices with 16 KB memory pages: a 64-bit library whose LOAD segments are
// aligned for 4 KB pages does not load there (or runs in a compatibility mode with a warning), and
// one whose RELRO segment ends inside a 16 KB page that also holds writable data crashes when that
// data is written. Google Play refuses an update with such a library from 1 February 2027.
// Pure JDK, so the reader is tested without AGP's libraries (PageSizeTest), and the tests of built
// apps (ApkCheck) check the libraries of an APK and of a bundle with it.
//
//   pagesize --level warn|error --out report.txt [--jni-exclude <glob>]...
//            [--lib <entry> --lib-file <path> --lib-origin <origin>]...
//            [--zip <path> --zip-origin <origin>]...
//
// `--lib`: the entry the file is packaged under (`lib/<abi>/<name>`), or `lib/<abi>/` for a directory
// whose files are all packaged under that ABI. `--zip`: a zip part, whose `lib/<abi>/*.so` entries
// are checked.
package rules_flutter.android;

import java.io.IOException;
import java.io.PrintStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.PathMatcher;
import java.nio.file.Paths;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.stream.Stream;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

public final class PageSize {
  static final long PAGE = 16384;

  /** The ABIs whose libraries must be ready for 16 KB pages: Google's rule is for 64-bit devices. */
  static final Set<String> ABIS = Set.of("arm64-v8a", "x86_64");

  private static final int PT_LOAD = 1;
  private static final int PT_GNU_RELRO = 0x6474e552;

  private PageSize() {}

  /**
   * Why a library is not ready for 16 KB pages; empty when it is, and for a file that is not a
   * 64-bit ELF file (a 32-bit library is not checked, and one that is not ELF fails elsewhere). A
   * 64-bit ELF file whose program headers cannot be read is a finding, never an exception.
   */
  public static List<String> problems(ByteBuffer elf) {
    try {
      return read(elf);
    } catch (IndexOutOfBoundsException e) {
      return List.of("it is not a well-formed ELF file: its program headers cannot be read");
    }
  }

  private static List<String> read(ByteBuffer elf) {
    List<String> out = new ArrayList<>();
    if (elf.limit() < 64 || elf.get(0) != 0x7f || elf.get(1) != 'E' || elf.get(2) != 'L' || elf.get(3) != 'F' || elf.get(4) != 2) return out;
    ByteBuffer b = elf.duplicate().order(elf.get(5) == 2 ? ByteOrder.BIG_ENDIAN : ByteOrder.LITTLE_ENDIAN);
    long phoff = b.getLong(0x20);
    int phentsize = b.getShort(0x36) & 0xffff;
    int phnum = b.getShort(0x38) & 0xffff;
    // The table must lie in the file: compared without adding to `phoff`, which the file sets and
    // which can be near Long.MAX_VALUE (the size of the table is below 2^32, so it cannot overflow).
    long table = (long) phentsize * phnum;
    if (phentsize < 56 || phoff < 0 || phoff > b.limit() || table > b.limit() - phoff) {
      out.add("it is not a well-formed ELF file: its program headers are outside the file");
      return out;
    }
    List<long[]> loads = new ArrayList<>(); // vaddr, memsz
    long minAlign = Long.MAX_VALUE;
    long[] relro = null;
    for (int i = 0; i < phnum; i++) {
      int p = (int) (phoff + (long) i * phentsize);
      int type = b.getInt(p);
      long vaddr = b.getLong(p + 0x10);
      long memsz = b.getLong(p + 0x28);
      long align = b.getLong(p + 0x30);
      if (type == PT_LOAD) {
        loads.add(new long[] {vaddr, memsz});
        minAlign = Math.min(minAlign, align);
      } else if (type == PT_GNU_RELRO) {
        relro = new long[] {vaddr, memsz};
      }
    }
    if (minAlign < PAGE) {
      out.add("a LOAD segment is aligned to " + size(minAlign) + ", not 16 KB");
    }
    if (relro != null) {
      long end = relro[0] + relro[1];
      if (Long.remainderUnsigned(end, PAGE) != 0) {
        for (long[] l : loads) {
          if (Long.compareUnsigned(l[0], relro[0]) <= 0 && Long.compareUnsigned(relro[0], l[0] + l[1]) < 0
              && Long.compareUnsigned(l[0] + l[1], end) > 0) {
            out.add("its RELRO segment ends at 0x" + Long.toHexString(end)
                + ", inside a 16 KB page, and writable data follows it in the same LOAD segment");
            break;
          }
        }
      }
    }
    return out;
  }

  static List<String> problems(Path file) throws IOException {
    try (FileChannel ch = FileChannel.open(file, StandardOpenOption.READ)) {
      long size = ch.size();
      if (size < 64) return List.of();
      return problems(ch.map(FileChannel.MapMode.READ_ONLY, 0, Math.min(size, Integer.MAX_VALUE)));
    }
  }

  private static String size(long align) {
    if (align <= 1) return "nothing (" + align + ")";
    return align % 1024 == 0 ? (align / 1024) + " KB" : align + " bytes";
  }

  /** The ABI of an entry `lib/<abi>/<name>.so`, or null for any other entry. */
  static String abi(String entry) {
    String[] parts = entry.split("/");
    return parts.length == 3 && parts[0].equals("lib") && parts[2].endsWith(".so") ? parts[1] : null;
  }

  /** One wrong library, as the message names it. (A class, not a record: the tools compile as Java 11.) */
  static final class Finding {
    final String entry;
    final String origin;
    final String problem;

    Finding(String entry, String origin, String problem) {
      this.entry = entry;
      this.origin = origin;
      this.problem = problem;
    }

    @Override
    public boolean equals(Object o) {
      return o instanceof Finding && ((Finding) o).entry.equals(entry) && ((Finding) o).origin.equals(origin) && ((Finding) o).problem.equals(problem);
    }

    @Override
    public int hashCode() {
      return java.util.Objects.hash(entry, origin, problem);
    }
  }

  /** The message for wrong libraries: each with where it comes from, and the fixes. */
  static String message(List<Finding> findings, boolean error) {
    StringBuilder s = new StringBuilder();
    s.append(error ? "error: " : "warning: ")
        .append(findings.size() == 1 ? "1 native library is" : findings.size() + " native libraries are")
        .append(" not ready for Android devices with 16 KB memory pages:\n");
    for (Finding f : findings) {
      s.append("  ").append(f.entry).append(" (from ").append(f.origin).append("): ").append(f.problem).append('\n');
    }
    s.append("On such a device the app fails to load the library, or runs in a compatibility mode. Google Play refuses\n")
        .append("an update of an app that targets Android 15 (API level 35) or higher with such a library from\n")
        .append("1 February 2027. Fix: update the library to a version built for 16 KB pages, or link it with\n")
        .append("-Wl,-z,max-page-size=16384 (NDK r28 and later do by default). `page_size_check` of the\n")
        .append("flutter_android_app sets what this is: \"warn\", \"error\" or \"off\"; unset, it is an error for a\n")
        .append("release build that targets API level 35 or higher, and a warning otherwise.\n");
    return s.toString();
  }

  /** The `jniLibs` excludes of the app, matched as AGP matches them (see Apk.Patterns). */
  private static boolean excluded(List<PathMatcher> excludes, String entry) {
    Path p = Paths.get("/" + entry);
    for (PathMatcher m : excludes) {
      if (m.matches(p)) return true;
    }
    return false;
  }

  /** `pagesize ...` (see the top of this file). */
  static int run(List<String> args, PrintStream err) throws Exception {
    ToolArgs a = new ToolArgs(args, List.of());
    String level = a.one("--level");
    if (!level.equals("warn") && !level.equals("error")) throw new IllegalArgumentException("--level is warn or error, got " + level);
    List<PathMatcher> excludes = new ArrayList<>();
    for (String g : a.all("--jni-exclude")) {
      excludes.add(FileSystems.getDefault().getPathMatcher("glob:" + (g.startsWith("/") || g.startsWith("**") ? g : "/" + g)));
    }
    LinkedHashSet<Finding> findings = new LinkedHashSet<>();
    List<String> libs = a.all("--lib");
    List<String> files = a.all("--lib-file");
    List<String> origins = a.all("--lib-origin");
    if (files.size() != libs.size() || origins.size() != libs.size()) throw new IllegalArgumentException("each --lib needs one --lib-file and one --lib-origin");
    for (int i = 0; i < libs.size(); i++) {
      String entry = libs.get(i);
      Path file = Paths.get(files.get(i));
      if (entry.endsWith("/")) {
        List<Path> all;
        try (Stream<Path> s = Files.walk(file, java.nio.file.FileVisitOption.FOLLOW_LINKS)) {
          all = s.filter(Files::isRegularFile).sorted().collect(java.util.stream.Collectors.toList());
        }
        for (Path f : all) check(findings, entry + f.getFileName(), origins.get(i), excludes, f);
      } else {
        check(findings, entry, origins.get(i), excludes, file);
      }
    }
    List<String> zips = a.all("--zip");
    List<String> zipOrigins = a.all("--zip-origin");
    if (zipOrigins.size() != zips.size()) throw new IllegalArgumentException("each --zip needs one --zip-origin");
    for (int i = 0; i < zips.size(); i++) {
      try (ZipFile z = new ZipFile(zips.get(i))) {
        for (Enumeration<? extends ZipEntry> e = z.entries(); e.hasMoreElements();) {
          ZipEntry entry = e.nextElement();
          String abi = abi(entry.getName());
          if (abi == null || !ABIS.contains(abi) || excluded(excludes, entry.getName())) continue;
          byte[] content;
          try (java.io.InputStream in = z.getInputStream(entry)) {
            content = in.readAllBytes();
          }
          for (String p : problems(ByteBuffer.wrap(content))) findings.add(new Finding(entry.getName(), zipOrigins.get(i), p));
        }
      }
    }
    String report = findings.isEmpty() ? "" : message(new ArrayList<>(findings), level.equals("error"));
    Files.writeString(Paths.get(a.one("--out")), report, StandardCharsets.UTF_8);
    if (findings.isEmpty()) return 0;
    err.print(report);
    return level.equals("error") ? 1 : 0;
  }

  private static void check(Set<Finding> findings, String entry, String origin, List<PathMatcher> excludes, Path file) throws IOException {
    String abi = abi(entry);
    if (abi == null || !ABIS.contains(abi) || excluded(excludes, entry)) return;
    for (String p : problems(file)) findings.add(new Finding(entry, origin, p));
  }
}
