// Zip parts and the APK: written here, aligned, and signed with AGP's signer (apksig).
//
// Nothing is compressed twice. Dex archives, the linked resources, asset parts and the jars that carry
// Java resources are zip files whose entries are already compressed; the packer copies those bytes as
// they are and only writes headers, so packaging the whole app after a small edit is a copy and a
// signature, not a compression of everything.
package rules_flutter.android;

import com.android.apksig.ApkSigner;
import com.android.apksig.ApkSignerEngine;
import com.android.apksig.DefaultApkSignerEngine;
import com.android.apksig.apk.ApkUtils;
import com.android.apksig.util.DataSource;
import com.android.apksig.util.DataSources;
import com.android.apksig.zip.ZipSections;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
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
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.Certificate;
import java.security.cert.X509Certificate;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentMap;
import java.util.function.Predicate;
import java.util.stream.Stream;
import java.util.zip.CRC32;

final class Apk {
  static final int STORE = 0;
  static final int DEFLATE_FAST = 1; // what a debug build of AGP packages with
  static final int DEFLATE_DEFAULT = 6; // what a release build packages with

  // The timestamp AGP's packager writes on every entry: 1981-01-01 01:01:02.
  private static final int DOS_TIME = (1 << 11) | (1 << 5) | 1;
  private static final int DOS_DATE = (1 << 9) | (1 << 5) | 1;

  /** The most entries of a zip file without zip64: their number has 16 bits. */
  static final int MAX_ENTRIES = 0xffff;

  /** Writes a zip file: fixed timestamps, entries in the order given, stored entries aligned. */
  static final class ZipWriter implements Closeable {
    private final Path out;
    private final FileChannel ch;
    private final ByteArrayOutputStream central = new ByteArrayOutputStream();
    private final Map<String, Boolean> names = new HashMap<>();
    private long pos = 0;
    private int count = 0;

    ZipWriter(Path out) throws IOException {
      this.out = out;
      ch = FileChannel.open(out, StandardOpenOption.CREATE, StandardOpenOption.WRITE, StandardOpenOption.TRUNCATE_EXISTING);
    }

    boolean has(String name) {
      return names.containsKey(name);
    }

    private void write(ByteBuffer b) throws IOException {
      pos += b.remaining();
      while (b.hasRemaining()) ch.write(b);
    }

    private void header(String name, int method, long crc, long csize, long usize, int align) throws IOException {
      if (names.put(name, true) != null) throw new IOException("duplicate entry " + name);
      byte[] n = name.getBytes(StandardCharsets.UTF_8);
      int flags = n.length == name.length() ? 0 : 0x0800;
      // Stored data starts at a multiple of `align`; the padding is an extra field, as zipalign and
      // AGP's packager write it (header 0xd935: the alignment, then zeros).
      int extra = 0;
      if (method == 0 && align > 1) {
        long data = pos + 30 + n.length;
        int pad = (int) ((align - (data % align)) % align);
        if (pad > 0) {
          while (pad < 6) pad += align;
          extra = pad;
        }
      }
      ByteBuffer h = ByteBuffer.allocate(30 + n.length + extra).order(ByteOrder.LITTLE_ENDIAN);
      h.putInt(0x04034b50).putShort((short) 20).putShort((short) flags).putShort((short) method);
      h.putShort((short) DOS_TIME).putShort((short) DOS_DATE);
      h.putInt((int) crc).putInt((int) csize).putInt((int) usize);
      h.putShort((short) n.length).putShort((short) extra).put(n);
      if (extra > 0) {
        h.putShort((short) 0xd935).putShort((short) (extra - 4)).putShort((short) align);
        h.position(h.capacity());
      }
      ByteBuffer c = ByteBuffer.allocate(46 + n.length).order(ByteOrder.LITTLE_ENDIAN);
      c.putInt(0x02014b50).putShort((short) 20).putShort((short) 20).putShort((short) flags).putShort((short) method);
      c.putShort((short) DOS_TIME).putShort((short) DOS_DATE);
      c.putInt((int) crc).putInt((int) csize).putInt((int) usize);
      c.putShort((short) n.length).putShort((short) 0).putShort((short) 0).putShort((short) 0).putShort((short) 0);
      c.putInt(0).putInt((int) pos).put(n);
      central.write(c.array());
      count++;
      h.flip();
      write(h);
    }

    /** Adds content; `how` is STORE or a deflate level. Content that deflate does not shrink is stored. */
    void add(String name, byte[] data, int how, int align) throws IOException {
      CRC32 crc = new CRC32();
      crc.update(data);
      byte[] packed = how == STORE ? null : ZipArchive.deflate(data, how);
      if (packed != null && packed.length < data.length) {
        header(name, 8, crc.getValue(), packed.length, data.length, 1);
        write(ByteBuffer.wrap(packed));
      } else {
        header(name, 0, crc.getValue(), data.length, data.length, align);
        write(ByteBuffer.wrap(data));
      }
    }

    /** Copies an entry of another zip file without touching its bytes. */
    void copy(ZipArchive.ZipIn in, ZipArchive.Entry e, String name, int align) throws IOException {
      header(name, e.method, e.crc, e.csize, e.usize, align);
      long from = in.dataOffset(e);
      long left = e.csize;
      while (left > 0) {
        long n = in.ch.transferTo(from, left, ch);
        if (n <= 0) throw new IOException("short copy from " + in.path);
        from += n;
        left -= n;
      }
      pos += e.csize;
      ch.position(pos);
    }

    /** Adds a file from disk, stored and aligned, without reading it into memory. */
    void store(String name, Path file, int align) throws IOException {
      try (FileChannel src = FileChannel.open(file, StandardOpenOption.READ)) {
        long size = src.size();
        CRC32 crc = new CRC32();
        ByteBuffer buf = ByteBuffer.allocate(1 << 20);
        long at = 0;
        while (at < size) {
          buf.clear();
          int r = src.read(buf, at);
          if (r < 0) break;
          crc.update(buf.array(), 0, r);
          at += r;
        }
        header(name, 0, crc.getValue(), size, size, align);
        long from = 0;
        while (from < size) {
          long n = src.transferTo(from, size - from, ch);
          if (n <= 0) throw new IOException("short copy from " + file);
          from += n;
        }
        pos += size;
        ch.position(pos);
      }
    }

    /**
     * Fails when a zip file without zip64, which Android does not read, cannot hold `count` entries that end at `end`.
     * Every offset and packed size is below `end`; the sizes come from arrays and from zip files that `ZipIn` reads.
     */
    static void checkLimits(Path out, int count, long end) throws IOException {
      if (count > MAX_ENTRIES) {
        throw new IOException(out.getFileName() + " has " + count + " entries, and Android reads zip files of at most " + MAX_ENTRIES);
      }
      if (end >= BundleDeflate.ZIP32_LIMIT) {
        throw new IOException(out.getFileName() + " has " + end + " bytes of entries, and Android reads zip files of less than 4 GB ("
            + BundleDeflate.ZIP32_LIMIT + " bytes)");
      }
    }

    @Override
    public void close() throws IOException {
      try (ch) {
        checkLimits(out, count, pos);
        byte[] cd = central.toByteArray();
        long cdOffset = pos;
        write(ByteBuffer.wrap(cd));
        ByteBuffer e = ByteBuffer.allocate(22).order(ByteOrder.LITTLE_ENDIAN);
        e.putInt(0x06054b50).putShort((short) 0).putShort((short) 0).putShort((short) count).putShort((short) count);
        e.putInt(cd.length).putInt((int) cdOffset).putShort((short) 0);
        e.flip();
        write(e);
      }
    }
  }

  /** The ELF machine (`e_machine`) of each Android ABI's native libraries. */
  static final Map<String, Integer> ELF_MACHINE = Map.of("armeabi-v7a", 40, "arm64-v8a", 183, "x86", 3, "x86_64", 62);

  /**
   * A native library packaged as `lib/<abi>/<name>` must be an ELF file of that ABI's machine: a
   * library built for another platform (the host's, when a transition is missing) would be packaged
   * without complaint and fail on the device, at `dlopen`.
   */
  static void checkElf(String entry, byte[] head) throws IOException {
    String[] parts = entry.split("/");
    Integer want = parts.length == 3 ? ELF_MACHINE.get(parts[1]) : null;
    if (want == null) return;
    boolean elf = head.length >= 20 && head[0] == 0x7f && head[1] == 'E' && head[2] == 'L' && head[3] == 'F';
    int machine = elf ? ((head[18] & 0xff) | ((head[19] & 0xff) << 8)) : -1;
    if (machine != want) {
      throw new IOException(entry + " is not a native library of " + parts[1] + ": "
          + (elf ? "its ELF machine is " + machine + ", and " + parts[1] + " is " + want : "it is not an ELF file")
          + ". A library in an Android app must be built for the app's ABI.");
    }
  }

  static void checkElf(String entry, Path file) throws IOException {
    byte[] head = new byte[20];
    int n;
    try (java.io.InputStream in = Files.newInputStream(file)) {
      n = in.readNBytes(head, 0, 20);
    }
    checkElf(entry, n == 20 ? head : new byte[0]);
  }

  /**
   * Strips one native library into `out` as AGP's stripDebugSymbols does: `llvm-strip --strip-unneeded`,
   * and a library the tool cannot read (a vendor library with a malformed section header, as in
   * its relocation table) is packaged as it is, with a warning, not a build failure. A strip program that cannot
   * be started is an error.
   */
  static void stripLibrary(String strip, Path in, Path out, java.io.PrintStream err) throws IOException, InterruptedException {
    Process p = new ProcessBuilder(strip, "--strip-unneeded", "-o", out.toString(), in.toString()).redirectErrorStream(true).start();
    String output = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    int code = p.waitFor();
    if (code == 0) {
      allowDelete(out);
      return;
    }
    err.println("warning: Unable to strip library '" + in + "' due to error " + code + " returned from '" + strip + "', packaging it as is.");
    if (!output.isBlank()) err.println(output.stripTrailing());
    Files.copy(in, out, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
    allowDelete(out);
  }

  /**
   * llvm-strip and llvm-objcopy give their output the mode of the library they read, and an output of
   * another action is read-only. Windows does not delete or replace a read-only file.
   */
  private static void allowDelete(Path file) {
    file.toFile().setWritable(true);
  }

  /**
   * `strip --strip <llvm-strip> [--entry <lib/<abi>/<name>>] [--keep-debug-symbols <glob>...] [--min-sdk <api> [--above-min-sdk <file name>]...] --out out.so library.so`:
   * one library of an app, stripped (see {@link #stripLibrary}), or copied verbatim when its APK
   * entry path matches `keepDebugSymbols`. With `--min-sdk`, a library the NDK built for a higher
   * API fails the build (see {@link NativeApi#problem}), unless its file name is one of `--above-min-sdk`.
   */
  static int strip(List<String> args, java.io.PrintStream err) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of());
    if (a.rest.size() != 1) throw new IllegalArgumentException("strip takes one library, got " + a.rest);
    Path in = Paths.get(a.rest.get(0));
    String problem = NativeApi.check(in.toString(), in, minSdk(a), a.all("--above-min-sdk"));
    if (problem != null) {
      err.println(problem);
      return 1;
    }
    Path out = Paths.get(a.one("--out"));
    String entry = a.opt("--entry");
    Patterns keepDebugSymbols = new Patterns(a.all("--keep-debug-symbols"));
    if (entry != null && keepDebugSymbols.matches(entry)) {
      Files.copy(in, out, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
      return 0;
    }
    stripLibrary(a.one("--strip"), in, out, err);
    return 0;
  }

  /** The app's minSdk that the libraries of a command are checked against; 0 for no check. */
  static int minSdk(AndroidTool.Args a) {
    String v = a.opt("--min-sdk");
    return v == null ? 0 : Integer.parseInt(v);
  }

  /**
   * `nativedir --abi <abi> --strip <llvm-strip> [--keep-debug-symbols <glob>...] [--min-sdk <api> [--above-min-sdk <file name>]...] --out part.zip <dir>...`:
   * the native libraries of directories whose content is known only when it is built (the libraries
   * of build hooks), as one zip part under `lib/<abi>/`, each checked to be of the ABI (and with
   * `--min-sdk`, built for at most that API) and stripped as AGP strips unless matched by `keepDebugSymbols`.
   */
  static int nativeDir(List<String> args, java.io.PrintStream err) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of());
    String abi = a.one("--abi");
    String strip = a.one("--strip");
    int minSdk = minSdk(a);
    List<String> aboveMinSdk = a.all("--above-min-sdk");
    Patterns keepDebugSymbols = new Patterns(a.all("--keep-debug-symbols"));
    Patterns jniPickFirsts = new Patterns(a.all("--jni-pick-first"));
    Path tmp = Files.createTempFile(Paths.get(a.one("--out")).toAbsolutePath().getParent(), "strip", ".so");
    String symbolsOut = a.all("--symbols-out").isEmpty() ? null : a.one("--symbols-out");
    Map<String, byte[]> written = new HashMap<>();
    Map<String, String> origins = new HashMap<>();
    try (ZipWriter z = new ZipWriter(Paths.get(a.one("--out")));
        ZipWriter symbols = symbolsOut == null ? null : new ZipWriter(Paths.get(symbolsOut))) {
      for (String dir : a.rest) {
        List<Path> files;
        try (Stream<Path> s = Files.walk(Paths.get(dir), java.nio.file.FileVisitOption.FOLLOW_LINKS)) {
          files = s.filter(Files::isRegularFile).sorted().toList();
        }
        for (Path f : files) {
          String entry = "lib/" + abi + "/" + f.getFileName();
          if (!entry.endsWith(".so")) {
            err.println(f + ": a file that is not a shared library (.so) in a directory of native libraries; an APK loads only lib/<abi>/*.so");
            return 1;
          }
          if (z.has(entry) && jniPickFirsts.matches(entry)) {
            continue;
          }
          checkElf(entry, f);
          String problem = NativeApi.check(entry + " (" + f + ")", f, minSdk, aboveMinSdk);
          if (problem != null) {
            err.println(problem);
            return 1;
          }
          boolean kept = keepDebugSymbols.matches(entry);
          byte[] packaged;
          if (kept) {
            packaged = Files.readAllBytes(f);
          } else {
            stripLibrary(strip, f, tmp, err);
            packaged = Files.readAllBytes(tmp);
          }
          if (z.has(entry)) {
            if (Arrays.equals(written.get(entry), packaged)) continue;
            err.println(entry + " comes from " + origins.get(entry) + " and from " + f + " with different content; "
                + "choose one with `packaging { jniLibs { pickFirsts += \"" + entry + "\" } }` in the app's Gradle file and pin again");
            return 1;
          }
          z.add(entry, packaged, STORE, 4);
          written.put(entry, packaged);
          origins.put(entry, f.toString());
          if (!kept && symbols != null && !addSymbols(symbols, a.one("--objcopy"), a.one("--level"), abi + "/" + f.getFileName(), f, tmp, err)) return 1;
        }
      }
    } finally {
      Files.deleteIfExists(tmp);
    }
    return 0;
  }

  /**
   * What AGP's ExtractNativeDebugMetadataTask takes from one native library for the app bundle,
   * as the entry `<abi>/<name>.sym` (the symbol table: `llvm-objcopy --strip-debug`) or
   * `<abi>/<name>.dbg` (`--only-keep-debug`), and as AGP nothing for a library that stripping did
   * not make smaller (it has no symbols to give). `name` is `<abi>/<the name the library is packaged under>`.
   */
  private static boolean addSymbols(ZipWriter z, String objcopy, String level, String name, Path library, Path stripped, java.io.PrintStream err)
      throws Exception {
    boolean full = level.equals("full");
    String entry = name + (full ? ".dbg" : ".sym");
    if (Files.size(library) == Files.size(stripped) || z.has(entry)) return true;
    Path out = Files.createTempFile(stripped.toAbsolutePath().getParent(), "symbols", full ? ".dbg" : ".sym");
    try {
      Process p = new ProcessBuilder(objcopy, full ? "--only-keep-debug" : "--strip-debug", library.toString(), out.toString())
          .redirectErrorStream(true)
          .start();
      String output = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
      if (p.waitFor() != 0) {
        err.println("llvm-objcopy failed on " + library);
        if (!output.isBlank()) err.println(output.stripTrailing());
        return false;
      }
      z.add(entry, Files.readAllBytes(out), DEFLATE_DEFAULT, 1);
      return true;
    } finally {
      allowDelete(out);
      Files.deleteIfExists(out);
    }
  }

  /**
   * `nativesymbols --objcopy <llvm-objcopy> --level symbol_table|full --out symbols.zip <abi>=<library>=<stripped>...`:
   * the symbol files of native libraries for an app bundle (see `addSymbols`).
   */
  static int nativeSymbols(List<String> args, java.io.PrintStream err) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of());
    Patterns keepDebugSymbols = new Patterns(a.all("--keep-debug-symbols"));
    try (ZipWriter z = new ZipWriter(Paths.get(a.one("--out")))) {
      for (String spec : a.rest) {
        String[] parts = spec.split("=", 3);
        Path stripped = Paths.get(parts[2]);
        if (keepDebugSymbols.matches("lib/" + parts[0] + "/" + stripped.getFileName())) continue;
        if (!addSymbols(z, a.one("--objcopy"), a.one("--level"), parts[0] + "/" + stripped.getFileName(), Paths.get(parts[1]), stripped, err)) return 1;
      }
    }
    return 0;
  }

  /**
   * `nativeassets --out NativeAssetsManifest.json <flutter_assets directory>...`: the native-assets
   * manifest of an app built for several ABIs. The Dart payload is built once per ABI, and each build's
   * manifest lists the targets of that build only (`android_arm64`, ...); the app's lists every target it
   * ships, as the Flutter tool writes it for a build of several target platforms, so a device of any of
   * the ABIs finds its native assets.
   */
  static int nativeAssets(List<String> args, java.io.PrintStream err) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of());
    com.google.gson.JsonObject merged = null;
    for (String entry : a.rest) {
      Path given = Paths.get(entry);
      Path file = Files.isDirectory(given) ? given.resolve("NativeAssetsManifest.json") : given;
      if (!Files.isRegularFile(file)) throw new IOException(file + " does not exist: the Dart payload has no native-assets manifest");
      com.google.gson.JsonObject m = com.google.gson.JsonParser.parseString(Files.readString(file, StandardCharsets.UTF_8)).getAsJsonObject();
      if (merged == null) {
        merged = m;
        continue;
      }
      if (!merged.get("format-version").equals(m.get("format-version"))) {
        throw new IOException(file + " has format-version " + m.get("format-version") + ", the first manifest has " + merged.get("format-version"));
      }
      com.google.gson.JsonObject into = merged.getAsJsonObject("native-assets");
      for (Map.Entry<String, com.google.gson.JsonElement> t : m.getAsJsonObject("native-assets").entrySet()) {
        if (into.has(t.getKey()) && !into.get(t.getKey()).equals(t.getValue())) {
          throw new IOException(file + " lists target " + t.getKey() + " differently from the manifest before it");
        }
        into.add(t.getKey(), t.getValue());
      }
    }
    if (merged == null) throw new IllegalArgumentException("nativeassets takes at least one flutter_assets directory");
    Files.writeString(Paths.get(a.one("--out")), merged.toString(), StandardCharsets.UTF_8);
    return 0;
  }

  /** `zip --out part.zip [--store] [--release] [--no-compress <pattern>...] name=path ...`: files, or whole directories under a prefix, as one zip part. */
  static void zip(List<String> args) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of("--store", "--release"));
    boolean store = a.has("--store");
    int level = a.has("--release") ? DEFLATE_DEFAULT : DEFLATE_FAST;
    List<String> noCompress = a.all("--no-compress");
    try (ZipWriter z = new ZipWriter(Paths.get(a.one("--out")))) {
      for (String spec : a.rest) {
        int eq = spec.indexOf('=');
        String name = spec.substring(0, eq);
        Path path = Paths.get(spec.substring(eq + 1));
        List<Path> files;
        if (Files.isDirectory(path)) {
          try (Stream<Path> s = Files.walk(path, java.nio.file.FileVisitOption.FOLLOW_LINKS)) {
            files = s.filter(Files::isRegularFile).sorted().toList();
          }
        } else {
          files = List.of(path);
        }
        for (Path f : files) {
          String entry = f.equals(path) ? name : name + "/" + path.relativize(f).toString().replace(File.separatorChar, '/');
          if (z.has(entry)) continue;
          if (store || NoCompress.stored(entry, noCompress)) {
            z.store(entry, f, 4);
          } else {
            z.add(entry, Files.readAllBytes(f), level, 4);
          }
        }
      }
    }
  }

  /** AGP's packaging rules: glob patterns matched against the entry path with a leading slash. */
  static final class Patterns extends PackagingPatterns {
    Patterns(List<String> globs) {
      super(globs);
    }
  }

  private static final class JavaResource {
    ZipArchive.ZipIn zip;
    ZipArchive.Entry entry;
    List<byte[]> merged; // set when the path is merged from several jars
  }

  /**
   * Java resources: everything in the runtime jars that is not a class, under the app's
   * `packaging { resources { excludes, pickFirsts, merges } }`, in classpath order. An entry whose
   * name `stored` accepts is not compressed, whatever it is in its jar.
   */
  static void writeJavaResources(ZipWriter z, List<ZipArchive.ZipIn> open, List<String> jars, Patterns excludes, Patterns pickFirsts, Patterns merges, int level, Predicate<String> stored, String prefix) throws IOException {
    Map<String, JavaResource> resources = new LinkedHashMap<>();
    for (String jar : jars) {
      ZipArchive.ZipIn in = new ZipArchive.ZipIn(Paths.get(jar));
      open.add(in);
      if (isAar(in)) continue;
      for (ZipArchive.Entry e : in.entries) {
        String n = e.name;
        if (n.endsWith("/") || n.endsWith(".class") || (n.startsWith("lib/") && n.endsWith(".so"))) continue;
        if (excludes.matches(n)) continue;
        JavaResource r = resources.get(n);
        if (r == null) {
          r = new JavaResource();
          r.zip = in;
          r.entry = e;
          resources.put(n, r);
        } else if (pickFirsts.matches(n)) {
          continue;
        } else if (merges.matches(n)) {
          if (r.merged == null) {
            r.merged = new ArrayList<>();
            r.merged.add(r.zip.content(r.entry));
          }
          r.merged.add(in.content(e));
        } else if (r.entry.crc != e.crc || r.entry.usize != e.usize || !Arrays.equals(r.zip.content(r.entry), in.content(e))) {
          throw new IOException(n + " is in " + r.zip.path + " and in " + in.path + " with different content; "
              + "choose with `packaging { resources { pickFirsts += \"" + n + "\" } }` (or `merges`, `excludes`) in the app's Gradle file and pin again");
        }
      }
    }
    for (Map.Entry<String, JavaResource> r : resources.entrySet()) {
      JavaResource v = r.getValue();
      String name = prefix + r.getKey();
      if (z.has(name)) continue;
      int how = stored.test(name) ? STORE : level;
      if (v.merged != null) {
        ByteArrayOutputStream all = new ByteArrayOutputStream();
        for (byte[] part : v.merged) {
          if (all.size() > 0 && all.toByteArray()[all.size() - 1] != '\n') all.write('\n');
          all.write(part);
        }
        z.add(name, all.toByteArray(), how, 4);
      } else if ((v.entry.method == 0 && v.entry.usize > 0) || (v.entry.method != 0 && how == STORE)) {
        z.add(name, v.zip.content(v.entry), how, 4);
      } else {
        z.copy(v.zip, v.entry, name, 4);
      }
    }
  }

  /**
   * An AAR served under a `.jar` name (some repositories do, though the POM says `aar`): the archive has
   * the AAR's parts at its root, `AndroidManifest.xml` and `classes.jar`. They are not Java resources,
   * and several such archives would collide on them (`R.txt` is in both, with other content).
   */
  static boolean isAar(ZipArchive.ZipIn in) {
    boolean manifest = false;
    boolean classes = false;
    for (ZipArchive.Entry e : in.entries) {
      if (e.name.equals("AndroidManifest.xml")) manifest = true;
      else if (e.name.equals("classes.jar")) classes = true;
    }
    return manifest && classes;
  }

  /** The Java resources of the runtime jars as one jar, merged as AGP's mergeJavaResource merges them. */
  static void mergeJavaResources(Path out, List<String> jars, List<String> excludes, List<String> pickFirsts, List<String> merges, int level) throws IOException {
    List<ZipArchive.ZipIn> open = new ArrayList<>();
    try (ZipWriter z = new ZipWriter(out)) {
      writeJavaResources(z, open, jars, new Patterns(excludes), new Patterns(pickFirsts), new Patterns(merges), level, name -> false, "");
    } finally {
      for (ZipArchive.ZipIn in : open) in.close();
    }
  }

  private static final ConcurrentMap<String, ApkSigner.SignerConfig> SIGNERS = new ConcurrentHashMap<>();

  /** The SHA-256 of `content`, in hexadecimal: the name of what the worker keeps of it. */
  static String contentName(byte[] content) throws Exception {
    return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256").digest(content));
  }

  /** The key store in `content`, of the type its first bytes say, as `KeyStore.getInstance(File, char[])` finds it. */
  private static KeyStore keyStore(byte[] content, String password) throws Exception {
    int magic = content.length < 4 ? 0 : ByteBuffer.wrap(content).getInt();
    String type = magic == 0xfeedfeed ? "JKS" : magic == 0xcececece ? "JCEKS" : magic >>> 24 == 0x30 ? "PKCS12" : null;
    if (type == null) throw new IOException("it is no PKCS12, JKS or JCEKS file");
    KeyStore ks = KeyStore.getInstance(type);
    ks.load(new java.io.ByteArrayInputStream(content), password.toCharArray());
    return ks;
  }

  /**
   * The signer of a key store's key. Kept for the worker's next request, by the key store's content: the
   * user's key store can change between builds at the same path. The key comes from the bytes that name
   * it, as the file can change after they were read.
   */
  static ApkSigner.SignerConfig signer(String keystore, String storePass, String alias, String keyPass) throws Exception {
    byte[] content = Files.readAllBytes(Paths.get(keystore));
    String key = contentName(content) + "\n" + alias + "\n" + storePass + "\n" + keyPass;
    ApkSigner.SignerConfig cached = SIGNERS.get(key);
    if (cached != null) return cached;
    KeyStore ks;
    try {
      ks = keyStore(content, storePass);
    } catch (java.security.KeyStoreException | IOException e) {
      throw new IOException("cannot open the debug key store " + keystore + " with its password (keystore_password of the flutter_android_debug_key): " + e.getMessage(), e);
    }
    if (!ks.containsAlias(alias)) {
      throw new IOException("no key " + alias + " in " + keystore + " (alias of the flutter_android_debug_key); it has " + java.util.Collections.list(ks.aliases()));
    }
    PrivateKey pk;
    try {
      pk = (PrivateKey) ks.getKey(alias, keyPass.toCharArray());
    } catch (java.security.UnrecoverableKeyException e) {
      throw new IOException("cannot read the key " + alias + " of " + keystore + " with its password (key_password of the flutter_android_debug_key)", e);
    }
    if (pk == null) throw new IOException("no key " + alias + " in " + keystore);
    List<X509Certificate> certs = new ArrayList<>();
    for (Certificate cert : ks.getCertificateChain(alias)) certs.add((X509Certificate) cert);
    ApkSigner.SignerConfig created = new ApkSigner.SignerConfig.Builder(alias.toUpperCase(java.util.Locale.ROOT), pk, certs).build();
    ApkSigner.SignerConfig existing = SIGNERS.putIfAbsent(key, created);
    return existing != null ? existing : created;
  }

  /**
   * The files that go in uncompressed, from where they are, with no zip part between: `--stored-file
   * NAME=FILE` in the order given, then every file of the directories of `--stored-tree NAME=DIR` and the
   * `--stored-overlay NAME=FILE` files, sorted by entry name (an overlay replaces a tree file of its name).
   * The same entries, in the same order and stored the same way, as a `zip --store` part of the same
   * arguments (`files`, then `trees`) that `--zip` would copy.
   */
  static void writeStoredFiles(ZipWriter z, AndroidTool.Args a) throws IOException {
    for (String spec : a.all("--stored-file")) {
      int eq = spec.indexOf('=');
      String name = spec.substring(0, eq);
      if (!z.has(name)) z.store(name, Paths.get(spec.substring(eq + 1)), 4);
    }
    TreeMap<String, Path> tree = new TreeMap<>();
    for (String spec : a.all("--stored-tree")) {
      int eq = spec.indexOf('=');
      String name = spec.substring(0, eq);
      Path dir = Paths.get(spec.substring(eq + 1));
      try (Stream<Path> s = Files.walk(dir, java.nio.file.FileVisitOption.FOLLOW_LINKS)) {
        for (Path f : s.filter(Files::isRegularFile).toList()) {
          tree.putIfAbsent(name + "/" + dir.relativize(f).toString().replace(File.separatorChar, '/'), f);
        }
      }
    }
    for (String spec : a.all("--stored-overlay")) {
      int eq = spec.indexOf('=');
      tree.put(spec.substring(0, eq), Paths.get(spec.substring(eq + 1)));
    }
    for (Map.Entry<String, Path> e : tree.entrySet()) {
      if (!z.has(e.getKey())) z.store(e.getKey(), e.getValue(), 4);
    }
  }

  /**
   * `pack`: one APK (the whole app, the base or a split) from its parts, in the order AGP writes them:
   * literal entries, dex, native libraries, zip parts (assets), the linked resources, Java resources.
   */
  static void pack(List<String> args) throws Exception {
    AndroidTool.Args a = new AndroidTool.Args(args, List.of("--dex-store", "--native-compress", "--v1", "--no-v2", "--v3", "--release", "--unsigned"));
    // A debug build packages fast; a release build with the default level, as AGP does.
    int level = a.has("--release") ? DEFLATE_DEFAULT : DEFLATE_FAST;
    Path out = Paths.get(a.one("--out"));
    Path unsigned = Paths.get(a.one("--out") + ".unsigned");
    Patterns excludes = new Patterns(a.all("--exclude"));
    Patterns pickFirsts = new Patterns(a.all("--pick-first"));
    Patterns merges = new Patterns(a.all("--merge"));
    Patterns jniExcludes = new Patterns(a.all("--jni-exclude"));
    Patterns jniPickFirsts = new Patterns(a.all("--jni-pick-first"));
    List<String> noCompress = a.all("--no-compress");
    boolean storeAll = NoCompress.storesAll(noCompress);
    List<ZipArchive.ZipIn> open = new ArrayList<>();
    try {
      try (ZipWriter z = new ZipWriter(unsigned)) {
        for (String spec : a.all("--entry")) {
          int eq = spec.indexOf('=');
          z.add(spec.substring(0, eq), Files.readAllBytes(Paths.get(spec.substring(eq + 1))), storeAll ? STORE : level, 4);
        }
        for (String spec : a.all("--stored-entry")) {
          int eq = spec.indexOf('=');
          z.add(spec.substring(0, eq), Files.readAllBytes(Paths.get(spec.substring(eq + 1))), STORE, 4);
        }
        int dex = 0;
        boolean dexStore = a.has("--dex-store");
        for (String d : a.all("--dex")) {
          if (d.endsWith(".dex")) {
            dex++;
            String name = dex == 1 ? "classes.dex" : "classes" + dex + ".dex";
            Path p = Paths.get(d);
            if (dexStore) {
              z.store(name, p, 4);
            } else {
              z.add(name, Files.readAllBytes(p), level, 4);
            }
            continue;
          }
          ZipArchive.ZipIn in = new ZipArchive.ZipIn(Paths.get(d));
          open.add(in);
          List<ZipArchive.Entry> es = new ArrayList<>(in.entries);
          es.removeIf(e -> !e.name.endsWith(".dex"));
          es.sort((x, y) -> {
            // classes.dex, classes2.dex, ... classes10.dex
            int c = Integer.compare(x.name.length(), y.name.length());
            return c != 0 ? c : x.name.compareTo(y.name);
          });
          for (ZipArchive.Entry e : es) {
            dex++;
            String name = dex == 1 ? "classes.dex" : "classes" + dex + ".dex";
            if ((e.method == 0) == dexStore) {
              z.copy(in, e, name, 4);
            } else {
              z.add(name, in.content(e), dexStore ? STORE : level, 4);
            }
          }
        }
        boolean nativeCompress = a.has("--native-compress");
        int pageAlign = Integer.parseInt(a.opt("--page-align") == null ? "16384" : a.opt("--page-align"));
        Map<String, Path> natives = new LinkedHashMap<>();
        for (String spec : a.all("--native")) {
          int eq = spec.indexOf('=');
          Path file = Paths.get(spec.substring(eq + 1));
          String name = "lib/" + spec.substring(0, eq) + "/" + file.getFileName();
          if (jniExcludes.matches(name)) continue;
          Path first = natives.get(name);
          if (first == null) {
            checkElf(name, file);
            natives.put(name, file);
          } else if (!jniPickFirsts.matches(name) && Files.mismatch(first, file) != -1) {
            throw new IOException(name + " comes from " + first + " and from " + file + " with different content; "
                + "choose one with `packaging { jniLibs { pickFirsts += \"" + name + "\" } }` in the app's Gradle file and pin again");
          }
        }
        for (Map.Entry<String, Path> n : natives.entrySet()) {
          if (nativeCompress) {
            z.add(n.getKey(), Files.readAllBytes(n.getValue()), level, 4);
          } else {
            z.store(n.getKey(), n.getValue(), pageAlign);
          }
        }
        writeStoredFiles(z, a);
        List<String> abis = a.all("--abi");
        copyZipEntries(z, open, a.all("--zip"), abis, jniExcludes, jniPickFirsts, natives, pageAlign, 4, storeAll, noCompress);
        for (String ap : a.all("--resources")) {
          ZipArchive.ZipIn in = new ZipArchive.ZipIn(Paths.get(ap));
          open.add(in);
          for (ZipArchive.Entry e : in.entries) {
            if (!e.name.endsWith("/") && !z.has(e.name)) z.copy(in, e, e.name, 4);
          }
        }
        writeJavaResources(z, open, a.all("--java-res"), excludes, pickFirsts, merges, level, name -> storeAll || NoCompress.stored(name, noCompress), "");
      }
    } finally {
      for (ZipArchive.ZipIn in : open) in.close();
    }
    try {
      if (a.has("--unsigned")) {
        // Signed outside the build (see Sign.java): the aligned, unsigned APK is the build's output.
        Files.move(unsigned, out, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        return;
      }
      ApkSigner.SignerConfig config = signer(a.one("--keystore"), a.one("--ks-pass"), a.one("--key-alias"), a.one("--key-pass"));
      int minSdk = Integer.parseInt(a.one("--min-sdk"));
      if (!a.has("--v1") && signInPlace(config, unsigned, minSdk, !a.has("--no-v2"), a.has("--v3"))) {
        Files.move(unsigned, out, java.nio.file.StandardCopyOption.REPLACE_EXISTING);
      } else {
        sign(config, unsigned, out, minSdk, a.has("--v1"), !a.has("--no-v2"), a.has("--v3"));
      }
    } finally {
      Files.deleteIfExists(unsigned);
    }
  }

  /** Copies entries from zip parts, checking ELF headers, ABI filters, and `jniLibs.pickFirsts` collisions. */
  static void copyZipEntries(
      ZipWriter z,
      List<ZipArchive.ZipIn> open,
      List<String> zipParts,
      List<String> abis,
      Patterns jniExcludes,
      Patterns jniPickFirsts,
      Map<String, Path> natives,
      int libAlign,
      int defaultAlign)
      throws IOException {
    copyZipEntries(z, open, zipParts, abis, jniExcludes, jniPickFirsts, natives, libAlign, defaultAlign, false, List.of());
  }

  /** Copies entries from zip parts, checking ELF headers, ABI filters, `jniLibs.pickFirsts` collisions, and `noCompress`. */
  static void copyZipEntries(
      ZipWriter z,
      List<ZipArchive.ZipIn> open,
      List<String> zipParts,
      List<String> abis,
      Patterns jniExcludes,
      Patterns jniPickFirsts,
      Map<String, Path> natives,
      int libAlign,
      int defaultAlign,
      boolean storeAll,
      List<String> noCompress)
      throws IOException {
    Map<String, ZipArchive.ZipIn> zipLibIn = new HashMap<>();
    Map<String, ZipArchive.Entry> zipLibEntry = new HashMap<>();
    Map<String, String> zipLibPart = new HashMap<>();
    for (String part : zipParts) {
      ZipArchive.ZipIn in = new ZipArchive.ZipIn(Paths.get(part));
      open.add(in);
      for (ZipArchive.Entry e : in.entries) {
        if (e.name.endsWith("/")) continue;
        boolean lib = e.name.startsWith("lib/") && e.name.endsWith(".so");
        if (!lib) {
          if (!z.has(e.name)) {
            if (e.method != 0 && (storeAll || NoCompress.stored(e.name, noCompress))) {
              z.add(e.name, in.content(e), STORE, defaultAlign);
            } else {
              z.copy(in, e, e.name, defaultAlign);
            }
          }
          continue;
        }
        String[] parts = e.name.split("/", -1);
        if (parts.length != 3 || parts[1].isEmpty() || parts[2].isEmpty()) {
          throw new IOException("invalid native library zip entry " + e.name + " in " + part + "; expected lib/<abi>/<name>.so");
        }
        if (jniExcludes.matches(e.name) || (!abis.isEmpty() && !abis.contains(parts[1]))) continue;
        if (z.has(e.name)) {
          if (jniPickFirsts.matches(e.name)) continue;
          byte[] incoming = in.content(e);
          byte[] existing = natives.containsKey(e.name)
              ? Files.readAllBytes(natives.get(e.name))
              : (zipLibIn.containsKey(e.name) ? zipLibIn.get(e.name).content(zipLibEntry.get(e.name)) : null);
          if (existing != null && Arrays.equals(existing, incoming)) continue;
          String firstOrigin = natives.containsKey(e.name)
              ? natives.get(e.name).toString()
              : zipLibPart.getOrDefault(e.name, "<existing>");
          throw new IOException(e.name + " comes from " + firstOrigin + " and from " + part + " with different content; "
              + "choose one with `packaging { jniLibs { pickFirsts += \"" + e.name + "\" } }` in the app's Gradle file and pin again");
        }
        checkElf(e.name, in.content(e));
        zipLibIn.put(e.name, in);
        zipLibEntry.put(e.name, e);
        zipLibPart.put(e.name, part);
        z.copy(in, e, e.name, libAlign > 1 && e.method == 0 ? libAlign : defaultAlign);
      }
    }
  }

  /** Entries that {@link ApkSigner} drops, writes anew or reads, whatever the signature schemes. */
  private static final Set<String> SIGNER_ENTRIES = Set.of("pinlist.meta", "stamp-cert-sha256", "assets/com.android.hints.pins.txt");

  /**
   * Signs an aligned APK where it is, as {@link #sign} without a JAR signature, which copies the whole file. With an RSA
   * key the bytes are the same; an EC or DSA signature is random, and there only the signature's own bytes differ.
   * Nothing inside the archive depends on the key then: the signing block goes before the central directory.
   * Returns false, with the APK as it was, when there is no such signature to make, the signer would change an entry or
   * the APK has the most entries a zip file can have, a number that `ZipIn` takes for the mark of zip64.
   */
  static boolean signInPlace(ApkSigner.SignerConfig config, Path apk, int minSdk, boolean v2, boolean v3) throws Exception {
    if (!v2 && !v3) return false;
    try (DefaultApkSignerEngine engine = Bundle.createSignerEngine(config, minSdk, false, v2, v3)) {
      try (FileChannel ch = FileChannel.open(apk, StandardOpenOption.READ, StandardOpenOption.WRITE)) {
        DataSource file = DataSources.asDataSource(ch, 0, ch.size());
        ZipSections zip = ApkUtils.findZipSections(file);
        if (zip.getZipCentralDirectoryRecordCount() == MAX_ENTRIES) return false;
        try (ZipArchive.ZipIn in = new ZipArchive.ZipIn(apk)) {
          for (ZipArchive.Entry e : in.entries) {
            if (e.name.endsWith("/") || SIGNER_ENTRIES.contains(e.name)
                || engine.inputJarEntry(e.name).getOutputPolicy() != ApkSignerEngine.InputJarEntryInstructions.OutputPolicy.OUTPUT) {
              return false;
            }
          }
        }
        long entriesEnd = zip.getZipCentralDirectoryOffset();
        ByteBuffer directory = file.getByteBuffer(entriesEnd, (int) zip.getZipCentralDirectorySizeBytes());
        ByteBuffer end = zip.getZipEndOfCentralDirectory();
        ApkSignerEngine.OutputApkSigningBlockRequest2 request = engine.outputZipSections2(
            file.slice(0, entriesEnd), DataSources.asDataSource(directory), DataSources.asDataSource(end));
        byte[] block = request.getApkSigningBlock();
        long directoryStart = entriesEnd + request.getPaddingSizeBeforeApkSigningBlock() + block.length;
        ApkUtils.setZipEocdCentralDirectoryOffset(end, directoryStart);
        ch.position(entriesEnd);
        ByteBuffer[] rest = {ByteBuffer.allocate(request.getPaddingSizeBeforeApkSigningBlock()), ByteBuffer.wrap(block), directory, end};
        for (ByteBuffer b : rest) {
          while (b.hasRemaining()) ch.write(b);
        }
        request.done();
        engine.outputDone();
      }
      return true;
    }
  }

  /**
   * Signs an aligned APK with AGP's signer, keeping the alignment. The JAR signature (below API 24)
   * is named as AGP names it in an APK, `META-INF/CERT.SF` and `CERT.RSA`, whatever the key's alias.
   */
  static void sign(ApkSigner.SignerConfig config, Path unsigned, Path out, int minSdk, boolean v1, boolean v2, boolean v3) throws Exception {
    config = new ApkSigner.SignerConfig.Builder("CERT", config.getPrivateKey(), config.getCertificates()).build();
    new ApkSigner.Builder(List.of(config))
        .setInputApk(unsigned.toFile())
        .setOutputApk(out.toFile())
        .setMinSdkVersion(minSdk)
        .setV1SigningEnabled(v1)
        .setV2SigningEnabled(v2)
        .setV3SigningEnabled(v3)
        .setV4SigningEnabled(false)
        .setDebuggableApkPermitted(true)
        .setAlignmentPreserved(true)
        .build()
        .sign();
  }
}
